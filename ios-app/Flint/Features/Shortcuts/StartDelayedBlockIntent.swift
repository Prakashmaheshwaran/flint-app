#if canImport(AppIntents) && canImport(FamilyControls) && canImport(ManagedSettings) && canImport(DeviceActivity)
import AppIntents
import FamilyControls
import FlintCore
import Foundation

struct StartDelayedBlockIntent: AppIntent {
    static var title: LocalizedStringResource = "Start Delayed Block"
    static var description = IntentDescription("Wait from the time this runs, then block a saved list. Existing restrictions stay in place.")
    static var openAppWhenRun = false

    @Parameter(title: "Grace minutes", description: "Use 0 to block immediately.", default: 3)
    var graceMinutes: Int

    @Parameter(title: "Block minutes", default: 15)
    var blockMinutes: Int

    @Parameter(title: "Block list", description: "Choose a schedule or app group. Leave empty to use your last selection.")
    var scope: FlintBlockScopeEntity?

    static var parameterSummary: some ParameterSummary {
        Summary("Wait \(\.$graceMinutes) minutes, then block for \(\.$blockMinutes) minutes") {
            \.$scope
        }
    }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let message = try FlintDelayedBlockRunner.run(scopeID: scope?.id, graceMinutes: graceMinutes,
            blockMinutes: blockMinutes, resolver: .live, trigger: FlintDelayedBlockController().trigger)
        return .result(dialog: "\(message)")
    }
}

enum FlintDelayedBlockRunner {
    typealias Trigger = (String, FamilyActivitySelection, Int, Int)
        -> Result<FlintDelayedBlockTriggerResult, FlintDelayedBlockError>

    static func run(
        scopeID: String?,
        graceMinutes: Int,
        blockMinutes: Int,
        resolver: FlintBlockScopeResolver,
        now: () -> Date = Date.init,
        trigger: Trigger
    ) throws -> String {
        let scope = try resolver.resolve(scopeID)
        let result = try trigger(scope.name, scope.selection, graceMinutes, blockMinutes).get()
        return dialog(result, at: now())
    }

    /// Recomputes the displayed phase at reply time from the saved boundaries so an elapsed grace
    /// window or finished block never reports stale wording, and distinguishes elapsed grace
    /// awaiting monitor callback from confirmed active blocking.
    static func dialog(
        _ result: FlintDelayedBlockTriggerResult,
        at replyNow: Date = Date(),
        blockingConfirmed: Bool? = nil
    ) -> String {
        switch result {
        case .started(let status):
            if status.needsRepair { return "Flint needs attention. Open Flint to check protection." }
            let phase = effectivePhase(for: status, at: replyNow)
            switch phase {
            case .finished:
                return "This block has ended."
            case let .grace(start, end):
                return "Blocking starts at \(clock(start)) and ends at \(clock(end))."
            case let .blocking(end):
                let confirmed = blockingConfirmed ?? status.blockingConfirmed
                if !confirmed {
                    if let end {
                        return "Grace has ended. Blocking is awaiting confirmation until \(clock(end))."
                    }
                    return "Grace has ended. Blocking is awaiting confirmation."
                }
                if let end {
                    return "Blocking is active until \(clock(end))."
                }
                return "Blocking is active."
            }
        case .alreadyActive(let status):
            let phase = effectivePhase(for: status, at: replyNow)
            if case .finished = phase { return "This block has ended." }
            if status.needsRepair {
                return "Blocking is unconfirmed. The timer wasn’t extended. Open Flint to check protection."
            }
            let message: String
            switch phase {
            case .finished:
                return "This block has ended."
            case let .grace(start, end):
                message = "Grace is already running. Blocking starts at \(clock(start)) and ends at \(clock(end)). It wasn’t extended."
            case let .blocking(end):
                // When grace elapsed before DeviceActivityMonitorExtension confirmed shield
                // application, never mislead the user into thinking the shield is confirmed active.
                let confirmed = blockingConfirmed ?? status.blockingConfirmed
                if !confirmed {
                    message = "Grace has ended and blocking is awaiting confirmation. The timer wasn’t extended."
                } else if let end {
                    message = "Blocking is active until \(clock(end)). No grace was added. The end time is unchanged."
                } else {
                    message = "Blocking is active. No grace was added. The end time is unchanged."
                }
            }
            return message
        }
    }

    private enum ReplyPhase {
        case grace(start: Date, end: Date)
        case blocking(end: Date?)
        case finished
    }

    private static func effectivePhase(for status: FlintDelayedBlockStatus, at now: Date) -> ReplyPhase {
        if case .finished = status.phase { return .finished }
        let startValid = status.blockStart.timeIntervalSince1970.isFinite
        let endValid = status.blockEnd.timeIntervalSince1970.isFinite && status.blockEnd > status.blockStart
        if endValid && now >= status.blockEnd {
            return .finished
        }
        if status.phase.isBlocking || status.graceMinutes == 0 {
            return .blocking(end: endValid ? status.blockEnd : nil)
        }
        if startValid && endValid && now < status.blockStart {
            return .grace(start: status.blockStart, end: status.blockEnd)
        }
        return .blocking(end: endValid ? status.blockEnd : nil)
    }

    private static func clock(_ date: Date) -> String {
        date.formatted(date: .omitted, time: .shortened)
    }
}
#endif
