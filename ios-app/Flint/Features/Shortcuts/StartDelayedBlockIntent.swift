#if canImport(AppIntents) && canImport(FamilyControls) && canImport(ManagedSettings) && canImport(DeviceActivity)
import AppIntents
import FamilyControls
import FlintCore
import Foundation

struct StartDelayedBlockIntent: AppIntent {
    static var title: LocalizedStringResource = "Start Delayed Block"
    static var description = IntentDescription("Wait from the time this runs, then block a saved list. Existing restrictions stay in place.")
    static var openAppWhenRun = false
    static var authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    static let graceMinutesDescription = "Minutes to wait before blocking (0–60). Use 0 to block right away."
    static let blockMinutesDescription = "How long to block after the wait (1–720 minutes)."

    @Parameter(title: "Grace minutes", description: "Minutes to wait before blocking (0–60). Use 0 to block right away.", default: 3)
    var graceMinutes: Int

    @Parameter(title: "Block minutes", description: "How long to block after the wait (1–720 minutes).", default: 15)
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
    /// window never reports stale wording, distinguishes elapsed grace awaiting monitor callback
    /// from confirmed active blocking, and never claims the block has ended without confirmed release.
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
            case .awaitingRelease:
                return "The scheduled end time has passed, and release is awaiting confirmation. Open Flint to check protection."
            case let .grace(start, end):
                return "Blocking starts at \(clock(start)) and ends at \(clock(end))."
            case let .blocking(end):
                let confirmed = blockingConfirmed ?? status.blockingConfirmed
                if !confirmed {
                    return "Grace has ended. Blocking is awaiting confirmation."
                }
                if let end {
                    return "Blocking is active until \(clock(end))."
                }
                return "Blocking is active."
            }
        case .alreadyActive(let status):
            if status.needsRepair {
                return "Blocking is unconfirmed. The timer wasn’t extended. Open Flint to check protection."
            }
            let phase = effectivePhase(for: status, at: replyNow)
            switch phase {
            case .awaitingRelease:
                return "The scheduled end time has passed and release is awaiting confirmation. The timer wasn’t extended. Open Flint to check protection."
            case let .grace(start, end):
                return "Grace is already running. Blocking starts at \(clock(start)) and ends at \(clock(end)). It wasn’t extended."
            case let .blocking(end):
                // When grace elapsed before DeviceActivityMonitorExtension confirmed shield
                // application, never mislead the user into thinking the shield is confirmed active.
                let confirmed = blockingConfirmed ?? status.blockingConfirmed
                if !confirmed {
                    return "Grace has ended and blocking is awaiting confirmation. The timer wasn’t extended."
                } else if let end {
                    return "Blocking is active until \(clock(end)). No grace was added. The end time is unchanged."
                } else {
                    return "Blocking is active. No grace was added. The end time is unchanged."
                }
            }
        }
    }

    private enum ReplyPhase {
        case grace(start: Date, end: Date)
        case blocking(end: Date?)
        case awaitingRelease
    }

    private static func effectivePhase(for status: FlintDelayedBlockStatus, at now: Date) -> ReplyPhase {
        if case .finished = status.phase { return .awaitingRelease }
        let startValid = status.blockStart.timeIntervalSince1970.isFinite
        let endValid = status.blockEnd.timeIntervalSince1970.isFinite && status.blockEnd > status.blockStart
        if endValid && now >= status.blockEnd {
            return .awaitingRelease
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
