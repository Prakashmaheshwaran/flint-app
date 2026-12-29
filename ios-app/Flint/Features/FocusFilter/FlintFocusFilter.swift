#if canImport(AppIntents) && canImport(FamilyControls) && canImport(ManagedSettings) && canImport(DeviceActivity)
import AppIntents
import FlintCore

enum FlintFocusFilterError: LocalizedError, Equatable {
    case activationFailed(String)
    case statusUnavailable

    var errorDescription: String? {
        switch self {
        case let .activationFailed(reason): return reason
        case .statusUnavailable:
            return "Flint couldn’t verify whether the Focus filter is active, so nothing changed. Open Flint to check."
        }
    }
}

/// Flint's iOS **Focus Filter** (`SetFocusFilterIntent`). The user attaches it to a system Focus
/// (Settings → Focus → a Focus → Add Filter → Flint); iOS then runs `perform()` whenever that Focus
/// turns on or off. On → Flint starts a block of the chosen preset (Easy may last while the Focus
/// is on; Harder/Hardcore need a set length) unless another session is already running; off →
/// it asks to end that block under its tier: Easy ends, Harder starts its wait, Hardcore keeps
/// running until its end. Stopping the block inside Flint never turns the Focus off.
struct FlintFocusFilter: SetFocusFilterIntent {
    static var title: LocalizedStringResource = "Block apps during a Focus"

    static var description: IntentDescription? =
        "Start a Flint block automatically while this Focus is on. When the Focus ends, an Easy block stops; a Harder block starts its wait, then you confirm in Flint; a Hardcore block keeps running until its end."

    /// Which saved preset to block. Unset = whatever you last selected in Start focus.
    @Parameter(title: "Block")
    var preset: FlintAppGroupEntity?

    /// How hard the auto-started block is to stop, from Flint or by turning the Focus off.
    /// Choosing it here is the confirmation of its rights (ADR-012 §2), so its rights are stated
    /// here and in the summary below.
    @Parameter(title: "Strictness",
               description: "Easy ends with the Focus. Harder needs a wait, then confirming in Flint. Hardcore runs until the set end unless you use Emergency Pass.",
               default: .easy)
    var strictness: FocusFilterBreakLevel

    /// Harder and Hardcore blocks need a set length (ADR-012 §1); 0 = while the Focus is on,
    /// which is Easy-only. Filters saved by older builds read 0.
    @Parameter(title: "Minutes", description: "How long the block lasts. 0 = while the Focus is on (Easy only).", default: 0)
    var minutes: Int

    init() {}

    /// Summary shown for this filter in the Focus settings UI.
    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(
            title: "Block \(preset?.name ?? "your last selection")",
            subtitle: subtitle
        )
    }

    var subtitleText: String {
        if minutes < 0 {
            return "Minutes can’t be negative — set 0 or more"
        }
        if minutes > FlintShortcutsRunner.maxSessionMinutes {
            return "Minutes can’t exceed \(FlintShortcutsRunner.maxSessionMinutes) — choose a shorter length"
        }
        let unit = minutes == 1 ? "minute" : "minutes"
        switch (strictness.breakLevel, minutes > 0) {
        case (.easy, true): return "Easy, \(minutes) \(unit)"
        case (.easy, false): return "Easy, while the Focus is on"
        case (.harder, true): return "Harder, \(minutes) \(unit), ending needs a wait"
        case (.hardcore, true): return "Hardcore, \(minutes) \(unit), runs until the set end"
        case (_, false): return "\(strictness.label) needs a set length — set Minutes, or this won’t start"
        }
    }

    private var subtitle: LocalizedStringResource {
        "\(subtitleText)"
    }

    /// The block this filter's parameters describe. Preserves raw `minutes` so negative values are
    /// rejected explicitly instead of silently turning into open-ended Easy blocks.
    var sessionRequest: FlintSessionRequest {
        FlintSessionRequest(
            appGroupID: preset?.id,
            durationMinutes: minutes,
            breakLevel: strictness.breakLevel,
            allowListMode: false,
            name: FocusFilterController.sessionName
        )
    }

    func perform() async throws -> some IntentResult {
        let controller = FocusFilterController()
        try await Self.reconcile(
            readCurrent: { try await Self.current },
            request: sessionRequest,
            activate: { controller.activate($0) },
            deactivate: { controller.deactivate() },
            lastRefusalReason: { FlintSessionHealth.load().lastRefusal?.reason },
            recordFailure: { reason in
                FlintSessionHealth.recordRefusal(action: .start, name: FocusFilterController.sessionName, reason: reason)
            }
        )
        return .result()
    }

    /// Distinguishes `SetFocusFilterIntentError.notFound` (Focus is genuinely off -> deactivate)
    /// from unexpected/unavailable errors (leave protection unchanged and surface the failure),
    /// and never ignores a failed activation.
    static func reconcile(
        readCurrent: () async throws -> FlintFocusFilter,
        request: FlintSessionRequest,
        activate: (FlintSessionRequest) -> Bool,
        deactivate: () -> Void,
        lastRefusalReason: () -> String?,
        recordFailure: (String) -> Void
    ) async throws {
        let isActive: Bool
        do {
            _ = try await readCurrent()
            isActive = true
        } catch SetFocusFilterIntentError.notFound {
            isActive = false
        } catch {
            let reason = FlintFocusFilterError.statusUnavailable.errorDescription ?? "Focus status unavailable."
            recordFailure(reason)
            throw FlintFocusFilterError.statusUnavailable
        }

        if isActive {
            guard activate(request) else {
                let reason = lastRefusalReason() ?? "Flint couldn’t start the Focus block. Open Flint to check."
                throw FlintFocusFilterError.activationFailed(reason)
            }
        } else {
            deactivate()
        }
    }

    /// Pre-fill new filters in the Focus settings UI from the user's in-app Focus-Filter defaults.
    /// Easy always emits `0` (follows the Focus), and a missing/unreadable explicit group never
    /// silently retargets the suggestion to "your last selection".
    static func suggestedFocusFilters(for context: FocusFilterSuggestionContext) async -> [FlintFocusFilter] {
        buildSuggestedFilters(
            config: FlintFocusFilterConfig.load(),
            loadGroups: { FlintSavedGroupReader.loadIfAvailable() }
        )
    }

    static func buildSuggestedFilters(
        config: FlintFocusFilterConfig,
        loadGroups: () -> [FlintAppGroup]?
    ) -> [FlintFocusFilter] {
        let suggestion = FlintFocusFilter()
        suggestion.strictness = FocusFilterBreakLevel(config.breakLevel)
        suggestion.minutes = config.breakLevel == .easy
            ? 0
            : min(FlintShortcutsRunner.maxSessionMinutes, max(15, config.durationMinutes))
        if let id = config.appGroupID {
            guard let groups = loadGroups(), let group = groups.first(where: { $0.id == id }) else {
                return []
            }
            suggestion.preset = FlintAppGroupEntity(group)
        }
        return [suggestion]
    }
}
#endif
