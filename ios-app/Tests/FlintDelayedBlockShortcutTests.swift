#if canImport(AppIntents) && canImport(FamilyControls) && canImport(ManagedSettings) && canImport(DeviceActivity)
import XCTest
import FamilyControls
import ManagedSettings
@testable import Flint
@testable import FlintCore

final class FlintDelayedBlockShortcutTests: XCTestCase {
    private func selection(_ tag: String) throws -> FamilyActivitySelection {
        var value = FamilyActivitySelection()
        value.applicationTokens = [try fictionalRuleToken(tag)]
        return value
    }

    func testScheduleAndGroupKeepExactNamesAndSeparateIDs() throws {
        let schedule = FlintScheduleRule(id: "same:1 ", name: "Quiet hours ",
            schedule: .init(startHour: 21, endHour: 7), selection: try selection("night"), enabled: false)
        let group = FlintAppGroup(id: schedule.id, name: "Group", selection: try selection("group"))
        let resolver = FlintBlockScopeResolver(schedules: { [schedule] }, groups: { [group] },
            fallback: { XCTFail("Explicit choices must not fall back"); return nil })
        let choices = resolver.choices()
        XCTAssertEqual(choices.map(\.id), ["schedule:same:1 ", "group:same:1 "])
        XCTAssertEqual(choices.map(\.name), ["Quiet hours ", "Group"])
        let saved = try resolver.resolve("schedule:same:1 ")
        XCTAssertEqual(saved.name, "Quiet hours ")
        XCTAssertEqual(saved.selection, schedule.selection)
        let preset = try resolver.resolve("group:same:1 ")
        XCTAssertEqual(preset.name, group.name)
        XCTAssertEqual(preset.selection, group.selection)
    }

    func testAllowListAndDeletedScheduleNeverUseFallback() throws {
        let allow = FlintScheduleRule(id: "a", name: "Allow", schedule: .init(startHour: 9, endHour: 17),
            selection: try selection("allowed"), allowListMode: true)
        let resolver = FlintBlockScopeResolver(schedules: { [allow] }, groups: { [] },
            fallback: { XCTFail("Unexpected fallback"); return nil })
        XCTAssertTrue(resolver.choices().isEmpty)
        XCTAssertThrowsError(try resolver.resolve("schedule:a")) {
            XCTAssertEqual($0 as? FlintBlockScopeResolver.ScopeError, .allowList)
        }
        XCTAssertThrowsError(try resolver.resolve("schedule:deleted")) {
            XCTAssertEqual($0 as? FlintBlockScopeResolver.ScopeError, .unavailable)
        }
    }

    func testFallbackAndEmptyLists() throws {
        let last = try selection("last")
        let empty = FlintAppGroup(id: "empty", name: "Empty", selection: FamilyActivitySelection())
        let resolver = FlintBlockScopeResolver(schedules: { nil }, groups: { [empty] }, fallback: { last })
        XCTAssertEqual(try resolver.resolve(nil).selection, last)
        XCTAssertThrowsError(try resolver.resolve("group:empty")) {
            XCTAssertEqual($0 as? FlintDelayedBlockError, .emptySelection)
        }
        let missing = FlintBlockScopeResolver(schedules: { nil }, groups: { [] }, fallback: { nil })
        XCTAssertThrowsError(try missing.resolve(nil)) {
            XCTAssertEqual($0 as? FlintDelayedBlockError, .emptySelection)
        }
    }

    private func status(grace: Int, blocking: Bool, repair: Bool = false, enteredBlocking: Bool = false) -> FlintDelayedBlockStatus {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let end = start.addingTimeInterval(900)
        return FlintDelayedBlockStatus(id: UUID(), scopeName: "Quiet hours ",
            phase: blocking ? .blocking(until: end) : .grace(until: start, blockEnd: end),
            graceMinutes: grace, blockMinutes: 15, blockStart: start, blockEnd: end,
            needsRepair: repair, enteredBlocking: enteredBlocking)
    }

    func testStartedAndImmediateDialogs() throws {
        let rule = FlintScheduleRule(id: "night", name: "Quiet hours ",
            schedule: .init(startHour: 21, endHour: 7), selection: try selection("night"))
        let resolver = FlintBlockScopeResolver(schedules: { [rule] }, groups: { [] }, fallback: { nil })
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let end = start.addingTimeInterval(900)
        let startText = start.formatted(date: .omitted, time: .shortened)
        let endText = end.formatted(date: .omitted, time: .shortened)
        for grace in [3, 0] {
            let replyNow = grace == 0 ? start.addingTimeInterval(10) : start.addingTimeInterval(-180)
            let message = try FlintDelayedBlockRunner.run(
                scopeID: "schedule:night", graceMinutes: grace,
                blockMinutes: 15, resolver: resolver, now: { replyNow }
            ) { name, list, wait, duration in
                XCTAssertEqual(name, "Quiet hours ")
                XCTAssertEqual(list, rule.selection)
                XCTAssertEqual(wait, grace)
                XCTAssertEqual(duration, 15)
                return .success(.started(self.status(grace: wait, blocking: wait == 0)))
            }
            XCTAssertEqual(
                message,
                grace == 0
                    ? "Blocking is active until \(endText)."
                    : "Blocking starts at \(startText) and ends at \(endText)."
            )
        }
    }

    func testRetriggerUsesExistingPhaseAndDistinguishesUnconfirmedGraceElapsed() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let end = start.addingTimeInterval(900)
        let startText = start.formatted(date: .omitted, time: .shortened)
        let endText = end.formatted(date: .omitted, time: .shortened)

        XCTAssertEqual(
            FlintDelayedBlockRunner.dialog(.alreadyActive(status(grace: 3, blocking: false)), at: start.addingTimeInterval(-60)),
            "Grace is already running. Blocking starts at \(startText) and ends at \(endText). It wasn’t extended."
        )
        // Grace elapsed before monitor callback confirmed shield: must not claim active block.
        XCTAssertEqual(
            FlintDelayedBlockRunner.dialog(
                .alreadyActive(status(grace: 3, blocking: true)),
                at: start.addingTimeInterval(30),
                blockingConfirmed: false
            ),
            "Grace has ended and blocking is awaiting confirmation. The timer wasn’t extended."
        )
        // Live default uses status.enteredBlocking when blockingConfirmed is omitted.
        XCTAssertEqual(
            FlintDelayedBlockRunner.dialog(
                .alreadyActive(status(grace: 3, blocking: true, enteredBlocking: false)),
                at: start.addingTimeInterval(30)
            ),
            "Grace has ended and blocking is awaiting confirmation. The timer wasn’t extended."
        )
        XCTAssertEqual(
            FlintDelayedBlockRunner.dialog(
                .alreadyActive(status(grace: 3, blocking: true, enteredBlocking: true)),
                at: start.addingTimeInterval(30)
            ),
            "Blocking is active until \(endText). No grace was added. The end time is unchanged."
        )
        // Confirmed blocking reports exact end time without adding grace.
        XCTAssertEqual(
            FlintDelayedBlockRunner.dialog(
                .alreadyActive(status(grace: 3, blocking: true)),
                at: start.addingTimeInterval(30),
                blockingConfirmed: true
            ),
            "Blocking is active until \(endText). No grace was added. The end time is unchanged."
        )
        // Past blockEnd without confirmed release must not assume the block has ended.
        let pastEnd = FlintDelayedBlockRunner.dialog(
            .alreadyActive(status(grace: 3, blocking: true)),
            at: end.addingTimeInterval(5),
            blockingConfirmed: true
        )
        XCTAssertFalse(pastEnd.contains("has ended"))
        XCTAssertTrue(pastEnd.contains("awaiting confirmation"))
        XCTAssertTrue(pastEnd.contains("Open Flint to check protection."))

        // Unconfirmed finished phase with needsRepair prioritizes repair guidance over finished phase.
        let repairAtEnd = FlintDelayedBlockStatus(
            id: UUID(), scopeName: "Quiet hours ", phase: .finished,
            graceMinutes: 3, blockMinutes: 15, blockStart: start, blockEnd: end,
            needsRepair: true, enteredBlocking: true
        )
        let repairDialog = FlintDelayedBlockRunner.dialog(.alreadyActive(repairAtEnd), at: end.addingTimeInterval(5))
        XCTAssertFalse(repairDialog.contains("has ended"))
        XCTAssertTrue(repairDialog.contains("Open Flint to check protection."))

        // Unconfirmed finished phase without needsRepair still awaits release confirmation.
        let unconfirmedEnd = FlintDelayedBlockStatus(
            id: UUID(), scopeName: "Quiet hours ", phase: .finished,
            graceMinutes: 3, blockMinutes: 15, blockStart: start, blockEnd: end,
            needsRepair: false, enteredBlocking: true
        )
        let startedEndDialog = FlintDelayedBlockRunner.dialog(.started(unconfirmedEnd), at: end.addingTimeInterval(5))
        XCTAssertFalse(startedEndDialog.contains("has ended"))
        XCTAssertTrue(startedEndDialog.contains("awaiting confirmation"))
        XCTAssertTrue(startedEndDialog.contains("Open Flint to check protection."))

        // Unconfirmed started blocking after grace must not include a timestamp promising shields.
        let unconfirmedStarted = FlintDelayedBlockRunner.dialog(
            .started(status(grace: 3, blocking: true, enteredBlocking: false)),
            at: start.addingTimeInterval(30)
        )
        XCTAssertEqual(unconfirmedStarted, "Grace has ended. Blocking is awaiting confirmation.")
        XCTAssertFalse(unconfirmedStarted.contains(endText))

        XCTAssertTrue(
            FlintDelayedBlockRunner.dialog(
                .alreadyActive(status(grace: 3, blocking: true, repair: true)),
                at: start.addingTimeInterval(30),
                blockingConfirmed: true
            ).contains("Open Flint to check protection.")
        )
    }

    func testTriggerErrorPropagatesWithoutRetry() throws {
        let last = try selection("last")
        let resolver = FlintBlockScopeResolver(schedules: { nil }, groups: { [] }, fallback: { last })
        var attempts = 0
        XCTAssertThrowsError(try FlintDelayedBlockRunner.run(scopeID: nil, graceMinutes: 7, blockMinutes: 31,
            resolver: resolver) { _, list, wait, duration in
                attempts += 1
                XCTAssertEqual(list, last)
                XCTAssertEqual(wait, 7)
                XCTAssertEqual(duration, 31)
                return .failure(.registrationFailed)
            }) {
            XCTAssertEqual($0 as? FlintDelayedBlockError, .registrationFailed)
        }
        XCTAssertEqual(attempts, 1)
    }

    func testTodayAndShortcutDoNotClaimBlockingBeforeConfirmationOrDuringRepair() {
        let now = Date(timeIntervalSince1970: 1_800_000_002)
        for repairing in [false, true] {
            let unconfirmed = status(grace: 3, blocking: true, repair: repairing, enteredBlocking: repairing)
            let dialog = FlintDelayedBlockRunner.dialog(.alreadyActive(unconfirmed), at: now)
            let card = FlintDelayedBlockCardState.resolve(status: unconfirmed, at: now, liveGate: .enforcing)
            XCTAssertFalse(dialog.contains("Blocking is active"))
            XCTAssertTrue(dialog.contains(repairing ? "Open Flint" : "awaiting confirmation"))
            XCTAssertFalse(card.secondarySummary.contains("active until"))
            XCTAssertNotEqual(card.symbol, "lock.fill")
            XCTAssertFalse(card.subtitle.hasPrefix("Until "))
        }
    }

    func testDelayedBlockControllerRejectsExtremeIntMinMaxInputsWithoutMutatingActiveBlock() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("flint-delayed-boundary-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        var now = Date(timeIntervalSince1970: 1_800_000_000)
        var marker: Date?
        let clock = FlintClock(
            now: { now },
            monotonic: { 1000 },
            bootSessionID: { "boot-1" },
            calendar: {
                var cal = Calendar(identifier: .gregorian)
                cal.timeZone = TimeZone(secondsFromGMT: 0)!
                return cal
            }
        )
        var registered: Set<String> = []
        var shieldWrites = 0
        let env = FlintUsageEngineEnvironment(
            ledger: {
                FlintProtectionLedger(
                    directory: dir, clock: clock,
                    initializedMarker: { marker }, setInitializedMarker: { marker = $0 },
                    migrate: { $0.importLegacyPass(.absent, at: $1) }
                )
            },
            clock: clock,
            isAuthorizedForSetup: { true },
            isAuthorizedForEnforcement: { true },
            registeredActivities: { registered },
            hasMonitorEvent: { _, _ in true },
            ensureMonitor: { spec, _ in registered.insert(spec.name); return true },
            stopMonitors: { names in registered.subtract(names) },
            applyShield: { _, _ in shieldWrites += 1; return true },
            publishStatus: {},
            recordHealth: { _, _ in }
        )
        let controller = FlintDelayedBlockController(environment: env)
        let list = try selection("night")
        let started = try controller.trigger(scopeName: "Night", selection: list, graceMinutes: 3, blockMinutes: 15).get()
        guard case let .started(active) = started else { return XCTFail("Expected started") }
        let baselineMonitors = registered
        let baselineWrites = shieldWrites

        for badGrace in [Int.min, -1, FlintDelayedBlock.maxGraceMinutes + 1, Int.max] {
            let res = controller.trigger(scopeName: "Night", selection: list, graceMinutes: badGrace, blockMinutes: 15)
            guard case let .failure(.invalidGraceMinutes(v)) = res, v == badGrace else {
                return XCTFail("Expected invalidGraceMinutes(\(badGrace)), got \(res)")
            }
        }
        for badBlock in [Int.min, -1, 0, FlintDelayedBlock.maxBlockMinutes + 1, Int.max] {
            let res = controller.trigger(scopeName: "Night", selection: list, graceMinutes: 3, blockMinutes: badBlock)
            guard case let .failure(.invalidBlockMinutes(v)) = res, v == badBlock else {
                return XCTFail("Expected invalidBlockMinutes(\(badBlock)), got \(res)")
            }
        }

        // Existing delayed block, monitors, and shields are completely untouched.
        XCTAssertEqual(controller.status(at: now)?.id, active.id)
        XCTAssertEqual(controller.status(at: now)?.blockEnd, active.blockEnd)
        XCTAssertEqual(registered, baselineMonitors)
        XCTAssertEqual(shieldWrites, baselineWrites)
        now = now.addingTimeInterval(1)
    }
}
#endif
