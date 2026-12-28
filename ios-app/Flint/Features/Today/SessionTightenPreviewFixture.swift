#if DEBUG
import Foundation
import FamilyControls
import ManagedSettings
import FlintCore

/// DEBUG-only UI fixtures for simulator verification (`AT-S01..AT-S09`).
/// Never runs in release builds, never grants Screen Time, and never claims device enforcement.
enum SessionTightenPreviewFixture {
    struct Configuration {
        let session: FlintActiveSession
        let activeSelection: FamilyActivitySelection?
        let pomodoroPhase: FlintPomodoroPlan.Phase?
        let phaseRemaining: TimeInterval
        let ordinaryBreak: FlintOrdinaryGrantState.Record?
        let groups: [FlintAppGroup]?
        let sleepAllowGroupID: String?
    }

    static func syntheticToken<Token: Decodable>(_ sentinel: String) -> Token? {
        guard let data = try? JSONSerialization.data(
            withJSONObject: ["data": Data(sentinel.utf8).base64EncodedString()]
        ) else { return nil }
        return try? JSONDecoder().decode(Token.self, from: data)
    }

    static func selection(apps: [String] = [], websites: [String] = [], categories: [String] = []) -> FamilyActivitySelection {
        var result = FamilyActivitySelection(includeEntireCategory: false)
        result.applicationTokens = Set(apps.compactMap { syntheticToken($0) as ApplicationToken? })
        result.webDomainTokens = Set(websites.compactMap { syntheticToken($0) as WebDomainToken? })
        result.categoryTokens = Set(categories.compactMap { syntheticToken($0) as ActivityCategoryToken? })
        return result
    }

    static func loadConfiguration(arguments: [String] = ProcessInfo.processInfo.arguments) -> Configuration? {
        guard let i = arguments.firstIndex(of: "-FlintUIPreviewSession"),
              arguments.indices.contains(i + 1),
              let level = BreakLevel(rawValue: arguments[i + 1]) else { return nil }

        let now = Date()
        let allowList = arguments.contains("-FlintUIPreviewSessionAllowList")
        let nilSelection = arguments.contains("-FlintUIPreviewSessionNilSelection")
        let draftMode = value(after: "-FlintUIPreviewTightenDraft", in: arguments)
        let pomoMode = value(after: "-FlintUIPreviewSessionPomodoro", in: arguments)
        let groupsMode = value(after: "-FlintUIPreviewSessionGroups", in: arguments)
        let hasOrdinaryBreak = arguments.contains("-FlintUIPreviewSessionOrdinaryBreak")

        var pomodoro: FlintPomodoroPlan?
        var startedAt = now.addingTimeInterval(-13 * 60)
        var endsAt = now.addingTimeInterval(32 * 60 + 18)
        var phase: FlintPomodoroPlan.Phase?
        var phaseRemaining: TimeInterval = 0

        if let pomoMode {
            let plan = FlintPomodoroPlan(focusMinutes: 25, restMinutes: 5, rounds: 3, longRestMinutes: 15, longRestEvery: 2)
            pomodoro = plan
            let elapsed: TimeInterval
            switch pomoMode {
            case "rest":
                // First short rest starts at 25 min, lasts 5 min.
                elapsed = 26 * 60
            case "longRest":
                // Second rest (after round 2) is long rest: 25 + 5 + 25 = 55 min, lasts 15 min.
                elapsed = 57 * 60
            default:
                elapsed = 10 * 60
            }
            if let plan {
                startedAt = now.addingTimeInterval(-elapsed)
                endsAt = startedAt.addingTimeInterval(plan.totalDuration)
                let position = plan.phaseAt(elapsed: elapsed)
                phase = position.phase
                phaseRemaining = position.phase.map { max(0, $0.end - elapsed) } ?? 0
            }
        }

        let session = FlintActiveSession(
            id: "preview-session",
            name: pomodoro == nil ? "Deep work" : "Pomodoro",
            startedAt: startedAt,
            endsAt: endsAt,
            breakLevel: level,
            monitorName: "preview",
            plannedDuration: endsAt.timeIntervalSince(startedAt),
            pomodoro: pomodoro,
            allowListMode: allowList ? true : nil
        )

        let activeSelection: FamilyActivitySelection?
        if nilSelection {
            activeSelection = nil
        } else if draftMode == "overApps" {
            activeSelection = selection(apps: (1...48).map { "preview-app-\($0)" })
        } else if draftMode == "overWebs" {
            activeSelection = selection(apps: ["preview-app-1"], websites: (1...49).map { "preview-web-\($0)" })
        } else if draftMode == "overBoth" {
            activeSelection = selection(
                apps: (1...48).map { "preview-app-\($0)" },
                websites: (1...49).map { "preview-web-\($0)" }
            )
        } else {
            activeSelection = selection(apps: ["preview-app-1", "preview-app-2"])
        }

        let ordinaryBreak: FlintOrdinaryGrantState.Record? = hasOrdinaryBreak ? makePreviewBreakRecord(now: now, sessionID: session.id) : nil

        let groups: [FlintAppGroup]?
        let sleepAllowGroupID: String?
        switch groupsMode {
        case "populated":
            groups = [
                FlintAppGroup(id: "preview-group-social", name: "Social", selection: selection(apps: ["preview-social-1", "preview-social-2"])),
                FlintAppGroup(id: "preview-group-news", name: "News", selection: selection(websites: ["preview-news-1"]))
            ]
            sleepAllowGroupID = nil
        case "unavailable":
            groups = nil
            sleepAllowGroupID = nil
        case "withSleepAllow":
            groups = [
                FlintAppGroup(id: "preview-sleep-essentials", name: "Essentials", selection: selection(apps: ["preview-phone", "preview-messages"])),
                FlintAppGroup(id: "preview-group-social", name: "Social", selection: selection(apps: ["preview-social-1"]))
            ]
            sleepAllowGroupID = "preview-sleep-essentials"
        default:
            groups = []
            sleepAllowGroupID = nil
        }

        return Configuration(
            session: session,
            activeSelection: activeSelection,
            pomodoroPhase: phase,
            phaseRemaining: phaseRemaining,
            ordinaryBreak: ordinaryBreak,
            groups: groups,
            sleepAllowGroupID: sleepAllowGroupID
        )
    }

    static func initialDraftAdditions(arguments: [String] = ProcessInfo.processInfo.arguments) -> FamilyActivitySelection {
        guard let mode = value(after: "-FlintUIPreviewTightenDraft", in: arguments) else {
            return FamilyActivitySelection(includeEntireCategory: false)
        }
        switch mode {
        case "duplicate":
            return selection(apps: ["preview-app-1"])
        case "overApps":
            return selection(apps: ["preview-extra-app-1", "preview-extra-app-2", "preview-extra-app-3"])
        case "overWebs":
            return selection(websites: ["preview-extra-web-1", "preview-extra-web-2"])
        case "overBoth":
            return selection(
                apps: ["preview-extra-app-1", "preview-extra-app-2", "preview-extra-app-3"],
                websites: ["preview-extra-web-1", "preview-extra-web-2"]
            )
        case "valid":
            return selection(apps: ["preview-extra-app-1", "preview-extra-app-2"])
        default:
            return FamilyActivitySelection(includeEntireCategory: false)
        }
    }

    static func recoveryGateOverride(arguments: [String] = ProcessInfo.processInfo.arguments) -> FlintPassRecoveryGate? {
        guard let mode = value(after: "-FlintUIPreviewSessionRecoveryGate", in: arguments) else { return nil }
        switch mode {
        case "suspended":
            return .suspended(until: Date().addingTimeInterval(12 * 60))
        case "unavailable":
            return .unavailable
        default:
            return nil
        }
    }

    private static func value(after flag: String, in arguments: [String]) -> String? {
        guard let i = arguments.firstIndex(of: flag), arguments.indices.contains(i + 1) else { return nil }
        return arguments[i + 1]
    }

    private static func makePreviewBreakRecord(now: Date, sessionID: String) -> FlintOrdinaryGrantState.Record? {
        let current = FlintLedgerInstant(clock: .system)
        let bootID = current.bootID ?? "preview-boot"
        let startMonotonic = max(0, current.monotonic - 60)
        let accepted = FlintLedgerInstant(
            wall: current.wall.addingTimeInterval(-60),
            monotonic: startMonotonic,
            bootID: bootID
        )
        let deadline = FlintLedgerInstant(
            wall: accepted.wall.addingTimeInterval(300),
            monotonic: startMonotonic + 300,
            bootID: bootID
        )
        let target = FlintBreakScope.Target(kind: .application, token: Data("preview-app-1".utf8))
        let scope = FlintBreakScope(targets: [target])
        let cause = FlintBreakGrant.Cause(
            FlintCauseState(causeID: sessionID, kind: .session, tier: .easy, isActive: true, end: deadline.wall)
        )
        let encoder = JSONEncoder()
        func encodeObj<T: Encodable>(_ value: T) -> Any? {
            guard let data = try? encoder.encode(value) else { return nil }
            return try? JSONSerialization.jsonObject(with: data)
        }
        guard let scopeObj = encodeObj(scope),
              let causesObj = encodeObj([cause]),
              let acceptedObj = encodeObj(accepted),
              let deadlineObj = encodeObj(deadline),
              let targetsObj = encodeObj([target]) else { return nil }
        let grantObj: [String: Any] = [
            "version": FlintBreakGrant.currentVersion,
            "id": "preview-grant",
            "operationID": "preview-gen:preview-op",
            "scope": scopeObj,
            "causes": causesObj,
            "acceptedAt": acceptedObj,
            "deadline": deadlineObj
        ]
        let recordObj: [String: Any] = [
            "grant": grantObj,
            "authorities": [],
            "releasedTargets": targetsObj,
            "carrierCheckpoint": acceptedObj,
            "applicationPending": false,
            "events": []
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: recordObj) else { return nil }
        return try? JSONDecoder().decode(FlintOrdinaryGrantState.Record.self, from: data)
    }
}
#endif
