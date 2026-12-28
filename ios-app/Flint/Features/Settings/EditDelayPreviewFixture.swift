#if DEBUG
import Foundation
import FlintCore

/// DEBUG-only UI fixtures for Voluntary Edit Delay simulator verification (`ED-S01..ED-S04`).
/// Never runs in release builds and never claims Screen Time enforcement.
enum EditDelayPreviewFixture {
    enum Scenario: String {
        case off
        case armed
        case pending
        case reboot
        case pendingReduction
        case overlap
        case unavailableWritable
        case unavailableUnwritable
        case readyForHostDelete
        case deleteVetoed
    }

    struct Configuration {
        let scenario: Scenario
        let readState: FlintEditDelayReadState
        let storageWritable: Bool
        let sampleRuleName: String
        let samplePendingDelay: FlintPendingEditDelay?
        let sampleActiveEnd: Date?
    }

    static func load(arguments: [String] = ProcessInfo.processInfo.arguments) -> Configuration? {
        guard let i = arguments.firstIndex(of: "-FlintUIPreviewEditDelay"),
              arguments.indices.contains(i + 1),
              let scenario = Scenario(rawValue: arguments[i + 1]) else { return nil }

        let now = FlintLedgerInstant(clock: .system)
        let activeEnd = now.wall.addingTimeInterval(45 * 60)

        switch scenario {
        case .off:
            return Configuration(
                scenario: scenario,
                readState: .loaded(FlintEditDelayConfig(duration: .off)),
                storageWritable: true,
                sampleRuleName: "Bedtime",
                samplePendingDelay: nil,
                sampleActiveEnd: nil
            )
        case .armed:
            return Configuration(
                scenario: scenario,
                readState: .loaded(FlintEditDelayConfig(duration: .hour1)),
                storageWritable: true,
                sampleRuleName: "Bedtime",
                samplePendingDelay: nil,
                sampleActiveEnd: nil
            )
        case .pending:
            let pending = FlintPendingEditDelay(
                action: .turnOff,
                baseRevision: 2,
                snapshot: Data("turnOff".utf8),
                fingerprint: "preview-turnoff",
                anchor: FlintEditDelayAnchor(duration: 3_600, remainingSeconds: 42 * 60, instant: now),
                status: .countingDown
            )
            return Configuration(
                scenario: scenario,
                readState: .loaded(FlintEditDelayConfig(duration: .hour1)),
                storageWritable: true,
                sampleRuleName: "Bedtime",
                samplePendingDelay: pending,
                sampleActiveEnd: nil
            )
        case .reboot:
            let pending = FlintPendingEditDelay(
                action: .turnOff,
                baseRevision: 2,
                snapshot: Data("turnOff".utf8),
                fingerprint: "preview-reboot",
                anchor: FlintEditDelayAnchor(duration: 86_400, remainingSeconds: 20 * 3_600, instant: now, reanchoredAfterReboot: true),
                status: .countingDown
            )
            return Configuration(
                scenario: scenario,
                readState: .loaded(FlintEditDelayConfig(duration: .hours24)),
                storageWritable: true,
                sampleRuleName: "Bedtime",
                samplePendingDelay: pending,
                sampleActiveEnd: nil
            )
        case .pendingReduction:
            let setting = FlintEditDelayPendingSetting(
                target: .off,
                anchor: FlintEditDelayAnchor(duration: 21_600, remainingSeconds: 4 * 3_600 + 12 * 60, instant: now)
            )
            return Configuration(
                scenario: scenario,
                readState: .loaded(FlintEditDelayConfig(duration: .hours6, pendingChange: setting)),
                storageWritable: true,
                sampleRuleName: "Bedtime",
                samplePendingDelay: nil,
                sampleActiveEnd: nil
            )
        case .overlap:
            let pending = FlintPendingEditDelay(
                action: .turnOff,
                baseRevision: 2,
                snapshot: Data("turnOff".utf8),
                fingerprint: "preview-overlap",
                anchor: FlintEditDelayAnchor(duration: 3_600, remainingSeconds: 0, instant: now),
                status: .deferredToActiveOccurrence
            )
            return Configuration(
                scenario: scenario,
                readState: .loaded(FlintEditDelayConfig(duration: .hour1)),
                storageWritable: true,
                sampleRuleName: "Bedtime",
                samplePendingDelay: pending,
                sampleActiveEnd: activeEnd
            )
        case .unavailableWritable:
            return Configuration(
                scenario: scenario,
                readState: .unavailable,
                storageWritable: true,
                sampleRuleName: "Bedtime",
                samplePendingDelay: nil,
                sampleActiveEnd: nil
            )
        case .unavailableUnwritable:
            return Configuration(
                scenario: scenario,
                readState: .unavailable,
                storageWritable: false,
                sampleRuleName: "Bedtime",
                samplePendingDelay: nil,
                sampleActiveEnd: nil
            )
        case .readyForHostDelete:
            let pending = FlintPendingEditDelay(
                action: .delete,
                baseRevision: 2,
                snapshot: nil,
                fingerprint: "delete:preview",
                anchor: FlintEditDelayAnchor(duration: 900, remainingSeconds: 0, instant: now),
                status: .readyForHostDelete
            )
            return Configuration(
                scenario: scenario,
                readState: .loaded(FlintEditDelayConfig(duration: .minutes15)),
                storageWritable: true,
                sampleRuleName: "Bedtime",
                samplePendingDelay: pending,
                sampleActiveEnd: nil
            )
        case .deleteVetoed:
            let pending = FlintPendingEditDelay(
                action: .delete,
                baseRevision: 2,
                snapshot: nil,
                fingerprint: "delete:preview",
                anchor: FlintEditDelayAnchor(duration: 900, remainingSeconds: 0, instant: now),
                status: .deleteVetoed
            )
            return Configuration(
                scenario: scenario,
                readState: .loaded(FlintEditDelayConfig(duration: .minutes15)),
                storageWritable: true,
                sampleRuleName: "Bedtime",
                samplePendingDelay: pending,
                sampleActiveEnd: nil
            )
        }
    }
}
#endif
