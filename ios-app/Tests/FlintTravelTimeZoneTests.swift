import FamilyControls
import Foundation
import XCTest
@testable import Flint
@testable import FlintCore

/// Unit and presentation tests covering Wave 4 #1: Traveling Time-Zone Shift Guidance &
/// Idle-Rule Rebase (`TZ-U01..TZ-U10`, plus `foqos#694` `skippedOccurrence` composability).
/// Uses strictly synthetic fixtures and fake adapters — no live storage, permissions,
/// simulator launch, or physical-device claims.
final class FlintTravelTimeZoneTests: XCTestCase {

    // MARK: - Helpers

    private func date(_ iso: String) throws -> Date {
        try XCTUnwrap(ISO8601DateFormatter().date(from: iso))
    }

    private func zone(_ id: String) throws -> TimeZone {
        try XCTUnwrap(TimeZone(identifier: id))
    }

    private func makeSchedule(
        id: String = "focus-block",
        name: String = "Focus Block",
        days: Set<Int> = [2, 3, 4, 5, 6],
        startHour: Int = 9,
        startMinute: Int = 0,
        endHour: Int = 17,
        endMinute: Int = 0,
        tier: BreakLevel = .hardcore,
        allowListMode: Bool = false,
        enabled: Bool = true,
        timeZoneID: String = "America/New_York",
        oneShot: FlintRuleWindow? = nil,
        skippedOccurrence: FlintRuleWindow? = nil,
        queuedChange: FlintQueuedRuleChange? = nil,
        pendingEditDelay: FlintPendingEditDelay? = nil
    ) -> FlintScheduleRule {
        var protection = FlintRuleProtection(timeZoneID: timeZoneID)
        protection.queuedChange = queuedChange
        protection.pendingEditDelay = pendingEditDelay
        return FlintScheduleRule(
            id: id,
            name: name,
            schedule: FlintSchedule(
                daysOfWeek: days,
                startHour: startHour,
                startMinute: startMinute,
                endHour: endHour,
                endMinute: endMinute
            ),
            breakLevel: tier,
            selection: FamilyActivitySelection(),
            allowListMode: allowListMode,
            enabled: enabled,
            protection: protection,
            oneShot: oneShot,
            skippedOccurrence: skippedOccurrence
        )
    }

    private func installSchedules(_ rules: [FlintScheduleRule], in h: RuleHarness) -> [FlintScheduleRule] {
        XCTAssertTrue(FlintRuleStoreLock.prepareInitialization(environment: h.environment))
        let prepared = rules.map { item -> FlintScheduleRule in
            var rule = item
            let occ = rule.templateOccurrence(at: h.now)
            rule.protection?.occurrence = occ
            FlintRuleOccurrenceClock.observe(&rule, clock: h.clock)
            if rule.enabled {
                h.center.held[.init(rule.activityName)] = rule.registration(clock: h.clock)
            }
            return rule
        }
        XCTAssertTrue(FlintDesiredRules.save(prepared, key: .schedules, to: h.defaults))
        return prepared
    }

    private func armEditDelay(_ duration: FlintEditDelayDuration, in h: RuleHarness) {
        let store = FlintEditDelayStore(
            defaults: { h.defaults },
            ledger: { h.ledgerAvailable ? h.ledger : nil },
            clock: h.clock
        )
        let outcome = store.requestChange(to: duration, confirmed: true, origin: .interactive)
        guard case let .applied(config) = outcome else {
            return XCTFail("Expected Edit Delay \(duration) to arm, got \(outcome)")
        }
        XCTAssertEqual(config.duration, duration)
    }

    // MARK: - TZ-U01: Mismatch detection purity

    func testTZU01MismatchDetectionPurity() throws {
        // Monday 2026-10-26 11:00 UTC (07:00 America/New_York, 20:00 Asia/Tokyo)
        let now = try date("2026-10-26T11:00:00Z")
        let tokyo = try zone("Asia/Tokyo")

        let mismatchedRecurring = makeSchedule(id: "work", name: "Work", timeZoneID: "America/New_York")
        let mismatchedSleep = makeSchedule(
            id: FlintSleepRulesController.nightID,
            name: "Sleep Mode",
            days: [],
            startHour: 22,
            endHour: 7,
            allowListMode: true,
            timeZoneID: "America/New_York"
        )
        let matchingZone = makeSchedule(id: "local", name: "Local Block", timeZoneID: "Asia/Tokyo")
        let disabledSchedule = makeSchedule(id: "off", name: "Off Block", enabled: false, timeZoneID: "America/New_York")
        let oneShotSchedule = makeSchedule(
            id: "once",
            name: "One-Time",
            timeZoneID: "America/New_York",
            oneShot: FlintRuleWindow(start: try date("2026-10-26T14:00:00Z"), end: try date("2026-10-26T16:00:00Z"))
        )

        let mismatchedLimit = FlintLimitRule(
            id: "limit-social",
            name: "Social",
            thresholdMinutes: 30,
            enabled: true,
            protection: FlintRuleProtection(timeZoneID: "America/New_York")
        )
        let matchingLimit = FlintLimitRule(
            id: "limit-local",
            name: "Local Limit",
            thresholdMinutes: 45,
            enabled: true,
            protection: FlintRuleProtection(timeZoneID: "Asia/Tokyo")
        )
        let disabledLimit = FlintLimitRule(
            id: "limit-off",
            name: "Off Limit",
            thresholdMinutes: 20,
            enabled: false,
            protection: FlintRuleProtection(timeZoneID: "America/New_York")
        )

        let mismatchedOpen = FlintOpenLimitRule(
            id: "open-news",
            name: "News Opens",
            opensAllowed: 5,
            enabled: true,
            protection: FlintRuleProtection(timeZoneID: "Europe/London")
        )
        let disabledOpen = FlintOpenLimitRule(
            id: "open-off",
            name: "Off Opens",
            opensAllowed: 3,
            enabled: false,
            protection: FlintRuleProtection(timeZoneID: "Europe/London")
        )

        let summary = FlintTravelTimeZoneSummary.evaluate(
            schedules: [mismatchedRecurring, mismatchedSleep, matchingZone, disabledSchedule, oneShotSchedule],
            limits: [mismatchedLimit, matchingLimit, disabledLimit],
            openLimits: [mismatchedOpen, disabledOpen],
            at: now,
            currentTimeZone: tokyo
        )

        guard case let .mismatch(mismatch) = summary else {
            return XCTFail("Expected .mismatch, got \(summary)")
        }
        XCTAssertEqual(mismatch.currentTimeZoneID, "Asia/Tokyo")
        XCTAssertEqual(mismatch.rules.map(\.id), ["work", FlintSleepRulesController.nightID, "limit-social", "open-news"])
        XCTAssertEqual(mismatch.rules.map(\.kind), [.schedule, .sleep, .dailyLimit, .openLimit])
        XCTAssertEqual(mismatch.savedTimeZoneIDs, ["America/New_York", "Europe/London"])
        XCTAssertNil(mismatch.singleSavedTimeZoneID)

        // All matching -> .aligned
        let aligned = FlintTravelTimeZoneSummary.evaluate(
            schedules: [matchingZone, disabledSchedule, oneShotSchedule],
            limits: [matchingLimit, disabledLimit],
            openLimits: [disabledOpen],
            at: now,
            currentTimeZone: tokyo
        )
        XCTAssertEqual(aligned, .aligned(currentTimeZoneID: "Asia/Tokyo"))
        XCTAssertFalse(aligned.shouldShowBanner(dismissedZoneID: nil))
    }

    // MARK: - TZ-U02: Active vs. idle classification + pending changes

    func testTZU02ActiveVsIdleAndPendingClassification() throws {
        // Monday 2026-10-26 14:00 UTC = 10:00 America/New_York (EDT, UTC-4)
        let now = try date("2026-10-26T14:00:00Z")
        let tokyo = try zone("Asia/Tokyo")

        let idleRule = makeSchedule(id: "idle", name: "Evening Study", startHour: 18, endHour: 21, timeZoneID: "America/New_York")
        let activeRule = makeSchedule(id: "active", name: "Work Hours", startHour: 9, endHour: 17, timeZoneID: "America/New_York")

        let pendingAnchor = FlintEditDelayAnchor(
            duration: 3_600,
            remainingSeconds: 1_800,
            instant: FlintLedgerInstant(wall: now, monotonic: 1_000, bootID: "boot-1")
        )
        let pendingEditDelay = FlintPendingEditDelay(
            action: .turnOff,
            baseRevision: 1,
            snapshot: Data("{}".utf8),
            fingerprint: "fp-1",
            anchor: pendingAnchor
        )
        let editDelayRule = makeSchedule(
            id: "delay",
            name: "Delayed Block",
            startHour: 18,
            endHour: 21,
            timeZoneID: "America/New_York",
            pendingEditDelay: pendingEditDelay
        )

        let queued = FlintQueuedRuleChange(
            action: .edit,
            baseRevision: 1,
            window: FlintRuleWindow(start: try date("2026-10-26T13:00:00Z"), end: try date("2026-10-26T21:00:00Z")),
            snapshot: Data("{}".utf8),
            fingerprint: "fp-2"
        )
        let queuedRule = makeSchedule(
            id: "queued",
            name: "Queued Block",
            startHour: 18,
            endHour: 21,
            timeZoneID: "America/New_York",
            queuedChange: queued
        )

        let dailyLimit = FlintLimitRule(
            id: "limit-1",
            name: "Social",
            thresholdMinutes: 30,
            enabled: true,
            protection: FlintRuleProtection(timeZoneID: "America/New_York")
        )
        let openLimit = FlintOpenLimitRule(
            id: "open-1",
            name: "Feeds",
            opensAllowed: 5,
            enabled: true,
            protection: FlintRuleProtection(timeZoneID: "America/New_York")
        )

        let summary = FlintTravelTimeZoneSummary.evaluate(
            schedules: [idleRule, activeRule, editDelayRule, queuedRule],
            limits: [dailyLimit],
            openLimits: [openLimit],
            at: now,
            currentTimeZone: tokyo
        )

        guard case let .mismatch(mismatch) = summary else {
            return XCTFail("Expected .mismatch, got \(summary)")
        }
        let byID = Dictionary(uniqueKeysWithValues: mismatch.rules.map { ($0.id, $0.disposition) })
        XCTAssertEqual(byID["idle"], .idleEligible)
        XCTAssertEqual(byID["active"], .lockedActiveWindow)
        XCTAssertEqual(byID["delay"], .lockedPendingChange)
        XCTAssertEqual(byID["queued"], .lockedPendingChange)
        XCTAssertEqual(byID["limit-1"], .lockedDailyMetering)
        XCTAssertEqual(byID["open-1"], .lockedDailyMetering)
        XCTAssertEqual(mismatch.eligibleRules.map(\.id), ["idle"])
        XCTAssertEqual(mismatch.lockedRules.map(\.id), ["active", "delay", "queued", "limit-1", "open-1"])
    }

    // MARK: - foqos#694 Composability: skippedOccurrence exclusion & in-lock rejection

    func testSkippedOccurrenceExcludedAndRejectedInsideArbiterLock() throws {
        let h = try RuleHarness(); defer { h.clean() }
        // Monday 2026-10-26 11:00 UTC = 07:00 America/New_York (idle before 09:00–17:00 NY)
        h.now = try date("2026-10-26T11:00:00Z")
        let tokyo = try zone("Asia/Tokyo")

        // Upcoming skipped occurrence: Mon 09:00–17:00 EDT (13:00–21:00 UTC)
        let upcomingSkip = FlintRuleWindow(
            start: try date("2026-10-26T13:00:00Z"),
            end: try date("2026-10-26T21:00:00Z")
        )
        let skippedRule = makeSchedule(
            id: "skipped-upcoming",
            name: "Skipped Upcoming",
            startHour: 9,
            endHour: 17,
            timeZoneID: "America/New_York",
            skippedOccurrence: upcomingSkip
        )
        // Expired skipped occurrence (already ended yesterday): Fri 09:00–17:00 EDT
        let expiredSkip = FlintRuleWindow(
            start: try date("2026-10-23T13:00:00Z"),
            end: try date("2026-10-23T21:00:00Z")
        )
        let expiredSkippedRule = makeSchedule(
            id: "skipped-expired",
            name: "Expired Skip",
            startHour: 9,
            endHour: 17,
            timeZoneID: "America/New_York",
            skippedOccurrence: expiredSkip
        )
        let installed = installSchedules([skippedRule, expiredSkippedRule], in: h)

        // 1. Summary marks non-expired skippedOccurrence as .lockedPendingChange, expired as .idleEligible.
        let summary = FlintTravelTimeZoneSummary.evaluate(
            schedules: installed,
            limits: [],
            openLimits: [],
            at: h.now,
            clock: h.clock,
            currentTimeZone: tokyo
        )
        guard case let .mismatch(mismatch) = summary else {
            return XCTFail("Expected .mismatch, got \(summary)")
        }
        let byID = Dictionary(uniqueKeysWithValues: mismatch.rules.map { ($0.id, $0.disposition) })
        XCTAssertEqual(byID["skipped-upcoming"], .lockedPendingChange)
        XCTAssertEqual(byID["skipped-expired"], .idleEligible)

        // 2. Also verify during the skipped window itself (10:00 EDT = 14:00 UTC) with monotonic
        //    time genuinely advanced by 3 hours so FlintRuleOccurrenceClock.date reaches 14:00Z.
        let midSkip = try date("2026-10-26T14:00:00Z")
        let midSkipElapsed = midSkip.timeIntervalSince(h.now)
        XCTAssertEqual(midSkipElapsed, 3 * 3_600)
        var midSkipClock = h.clock
        midSkipClock.now = { midSkip }
        midSkipClock.monotonic = { h.monotonic + midSkipElapsed }
        XCTAssertEqual(FlintRuleOccurrenceClock.date(for: installed[0], clock: midSkipClock), midSkip)
        let midSkipSummary = FlintTravelTimeZoneSummary.evaluate(
            schedules: [installed[0]],
            limits: [],
            openLimits: [],
            at: midSkip,
            clock: midSkipClock,
            currentTimeZone: tokyo
        )
        XCTAssertEqual(midSkipSummary.lockedRules.first?.disposition, .lockedPendingChange)

        // 3. Attempting to rebase the skipped rule directly is REJECTED inside the arbiter lock!
        let controller = FlintSchedulesController(environment: h.environment)
        let outcome = controller.rebaseIdleTimeZone(
            ruleIDs: ["skipped-upcoming", "skipped-expired"],
            to: tokyo,
            origin: .interactive
        )
        XCTAssertEqual(
            outcome,
            .updated(
                updatedIDs: ["skipped-expired"],
                skipped: [.init(ruleID: "skipped-upcoming", reason: .skippedOccurrence)],
                targetTimeZoneID: "Asia/Tokyo"
            )
        )

        let reloaded = Dictionary(uniqueKeysWithValues: h.load(FlintScheduleRule.self).map { ($0.id, $0) })
        XCTAssertEqual(reloaded["skipped-upcoming"]?.protection?.timeZoneID, "America/New_York")
        XCTAssertEqual(reloaded["skipped-upcoming"]?.skippedOccurrence, upcomingSkip)
        XCTAssertEqual(reloaded["skipped-expired"]?.protection?.timeZoneID, "Asia/Tokyo")
        XCTAssertNil(reloaded["skipped-expired"]?.skippedOccurrence)

        // 4. Advance the live harness clock to midSkip (14:00Z wall + monotonic) and confirm
        //    the arbiter lock still rejects rebasing the skipped rule mid-skip.
        h.advance(to: midSkip)
        let midSkipRule = try XCTUnwrap(reloaded["skipped-upcoming"])
        XCTAssertEqual(FlintRuleOccurrenceClock.date(for: midSkipRule, clock: h.clock), midSkip)
        let midSkipOutcome = controller.rebaseIdleTimeZone(
            ruleIDs: ["skipped-upcoming"],
            to: tokyo,
            origin: .interactive
        )
        XCTAssertEqual(
            midSkipOutcome,
            .noEligibleRules(skipped: [.init(ruleID: "skipped-upcoming", reason: .skippedOccurrence)])
        )
        let afterMidSkip = Dictionary(uniqueKeysWithValues: h.load(FlintScheduleRule.self).map { ($0.id, $0) })
        XCTAssertEqual(afterMidSkip["skipped-upcoming"]?.protection?.timeZoneID, "America/New_York")
        XCTAssertEqual(afterMidSkip["skipped-upcoming"]?.skippedOccurrence, upcomingSkip)
    }

    // MARK: - TZ-U03: Fail-closed unreadable store

    func testTZU03FailClosedUnreadableStore() throws {
        let tokyo = try zone("Asia/Tokyo")
        let rule = makeSchedule(id: "work", timeZoneID: "America/New_York")

        // Any nil domain -> .unavailable and banner hidden
        let schedulesFailed = FlintTravelTimeZoneSummary.evaluate(
            schedules: nil,
            limits: [],
            openLimits: [],
            currentTimeZone: tokyo
        )
        XCTAssertEqual(schedulesFailed, .unavailable)
        XCTAssertFalse(schedulesFailed.shouldShowBanner(dismissedZoneID: nil))

        let limitsFailed = FlintTravelTimeZoneSummary.evaluate(
            schedules: [rule],
            limits: nil,
            openLimits: [],
            currentTimeZone: tokyo
        )
        XCTAssertEqual(limitsFailed, .unavailable)

        let openLimitsFailed = FlintTravelTimeZoneSummary.evaluate(
            schedules: [rule],
            limits: [],
            openLimits: nil,
            currentTimeZone: tokyo
        )
        XCTAssertEqual(openLimitsFailed, .unavailable)

        // Corrupt authoritative FlintSleepPair schedules image -> rebaseIdleTimeZone returns .unavailable with 0 writes
        let h = try RuleHarness(); defer { h.clean() }
        h.now = try date("2026-10-26T11:00:00Z")
        _ = installSchedules([rule], in: h)
        let corruptBytes = Data("{not-valid-json".utf8)
        try h.defaults.replacePairField("rules", with: corruptBytes)

        let controller = FlintSchedulesController(environment: h.environment)
        let outcome = controller.rebaseIdleTimeZone(ruleIDs: ["work"], to: tokyo, origin: .interactive)
        XCTAssertEqual(outcome, .unavailable)
        XCTAssertEqual(h.defaults.scheduleBytes, corruptBytes)

        // Corrupt unmigrated legacy schedules UserDefaults -> also fails closed with 0 writes
        let hLegacy = try RuleHarness(); defer { hLegacy.clean() }
        hLegacy.now = try date("2026-10-26T11:00:00Z")
        hLegacy.defaults.set(corruptBytes, forKey: FlintRuleStoreKey.schedules.rawValue)
        XCTAssertTrue(hLegacy.defaults.synchronize())

        let legacyController = FlintSchedulesController(environment: hLegacy.environment)
        let legacyOutcome = legacyController.rebaseIdleTimeZone(ruleIDs: ["work"], to: tokyo, origin: .interactive)
        XCTAssertEqual(legacyOutcome, .unavailable)
        XCTAssertEqual(hLegacy.defaults.data(forKey: FlintRuleStoreKey.schedules.rawValue), corruptBytes)
    }

    // MARK: - TZ-U04: Idle schedule rebase (Edit Delay OFF)

    func testTZU04IdleScheduleRebaseEditDelayOff() throws {
        let h = try RuleHarness(); defer { h.clean() }
        // Monday 2026-10-26 11:00 UTC = 07:00 NY (idle) and 20:00 Tokyo (idle)
        h.now = try date("2026-10-26T11:00:00Z")
        let tokyo = try zone("Asia/Tokyo")

        let initial = makeSchedule(
            id: "work",
            name: "Deep Work",
            days: [2, 3, 4, 5, 6],
            startHour: 9,
            startMinute: 30,
            endHour: 16,
            endMinute: 45,
            tier: .harder,
            allowListMode: true,
            timeZoneID: "America/New_York"
        )
        let installed = installSchedules([initial], in: h)[0]
        let oldActivity = installed.activityName
        let oldRevision = installed.revision
        let oldActivityRevision = try XCTUnwrap(installed.protection?.activityRevision)
        let oldIncarnation = try XCTUnwrap(installed.protection?.incarnation)

        let controller = FlintSchedulesController(environment: h.environment)

        // Non-interactive origin is rejected with 0 writes
        XCTAssertEqual(
            controller.rebaseIdleTimeZone(ruleIDs: ["work"], to: tokyo, origin: .background),
            .interactiveOriginRequired
        )
        XCTAssertEqual(h.load(FlintScheduleRule.self).first?.protection?.timeZoneID, "America/New_York")

        // Interactive rebase succeeds
        let outcome = controller.rebaseIdleTimeZone(ruleIDs: ["work"], to: tokyo, origin: .interactive)
        XCTAssertEqual(
            outcome,
            .updated(updatedIDs: ["work"], skipped: [], targetTimeZoneID: "Asia/Tokyo")
        )

        let saved = try XCTUnwrap(h.load(FlintScheduleRule.self).first(where: { $0.id == "work" }))
        XCTAssertEqual(saved.protection?.timeZoneID, "Asia/Tokyo")
        XCTAssertEqual(saved.revision, oldRevision + 1)
        XCTAssertEqual(saved.protection?.activityRevision, oldActivityRevision + 1)
        XCTAssertEqual(saved.protection?.incarnation, oldIncarnation)
        XCTAssertEqual(saved.schedule, initial.schedule)
        XCTAssertEqual(saved.breakLevel, .harder)
        XCTAssertEqual(saved.allowListMode, true)
        XCTAssertEqual(saved.selection, initial.selection)

        // Re-armed in target timezone and old activity retired
        XCTAssertNotEqual(saved.activityName, oldActivity)
        XCTAssertTrue(h.center.activities.contains(.init(saved.activityName)))
        XCTAssertFalse(h.center.activities.contains(.init(oldActivity)))
        XCTAssertEqual(h.center.held[.init(saved.activityName)]?.schedule.intervalStart.timeZone?.identifier, "Asia/Tokyo")
    }

    // MARK: - TZ-U05: Active schedule TOCTOU rejection

    func testTZU05ActiveScheduleTOCTOURejection() throws {
        let h = try RuleHarness(); defer { h.clean() }
        // Monday 2026-10-26 14:00 UTC = 10:00 America/New_York (active inside 09:00–17:00)
        h.now = try date("2026-10-26T14:00:00Z")
        let tokyo = try zone("Asia/Tokyo")

        let active = makeSchedule(id: "active-work", name: "Work", startHour: 9, endHour: 17, timeZoneID: "America/New_York")
        let idle = makeSchedule(id: "idle-evening", name: "Evening", startHour: 19, endHour: 22, timeZoneID: "America/New_York")
        let installed = installSchedules([active, idle], in: h)
        let activeBefore = installed[0]
        let activeOccurrenceBefore = try XCTUnwrap(activeBefore.occurrence(at: h.now, clock: h.clock))

        let controller = FlintSchedulesController(environment: h.environment)

        // Calling with only the active rule rejects cleanly with 0 writes
        let singleOutcome = controller.rebaseIdleTimeZone(ruleIDs: ["active-work"], to: tokyo, origin: .interactive)
        XCTAssertEqual(
            singleOutcome,
            .noEligibleRules(skipped: [.init(ruleID: "active-work", reason: .becameActive)])
        )

        // Calling with both active + idle rebases idle and rejects active inside lock
        let batchOutcome = controller.rebaseIdleTimeZone(
            ruleIDs: ["active-work", "idle-evening"],
            to: tokyo,
            origin: .interactive
        )
        XCTAssertEqual(
            batchOutcome,
            .updated(
                updatedIDs: ["idle-evening"],
                skipped: [.init(ruleID: "active-work", reason: .becameActive)],
                targetTimeZoneID: "Asia/Tokyo"
            )
        )

        let reloaded = Dictionary(uniqueKeysWithValues: h.load(FlintScheduleRule.self).map { ($0.id, $0) })
        XCTAssertEqual(reloaded["active-work"]?.protection?.timeZoneID, "America/New_York")
        XCTAssertEqual(reloaded["active-work"]?.revision, activeBefore.revision)
        XCTAssertEqual(reloaded["active-work"]?.occurrence(at: h.now, clock: h.clock), activeOccurrenceBefore)
        XCTAssertEqual(reloaded["idle-evening"]?.protection?.timeZoneID, "Asia/Tokyo")
    }

    // MARK: - TZ-U06: Voluntary Edit Delay queueing & unreadable delay store fail-closed

    func testTZU06VoluntaryEditDelayQueueingAndUnreadableStoreFailClosed() throws {
        // (a) Edit Delay ON -> queues in pendingEditDelay, keeps old zone until delay matures
        do {
            let h = try RuleHarness(); defer { h.clean() }
            // Monday 2026-10-26 11:00 UTC = 07:00 NY (2h before 09:00 NY), 20:00 Tokyo
            h.now = try date("2026-10-26T11:00:00Z")
            let tokyo = try zone("Asia/Tokyo")
            _ = installSchedules([makeSchedule(id: "work", startHour: 9, endHour: 17, timeZoneID: "America/New_York")], in: h)
            armEditDelay(.hour1, in: h)

            let controller = FlintSchedulesController(environment: h.environment)
            let outcome = controller.rebaseIdleTimeZone(ruleIDs: ["work"], to: tokyo, origin: .interactive)
            guard case let .queued(queuedIDs, skipped, targetID, delaySeconds, _) = outcome else {
                return XCTFail("Expected .queued, got \(outcome)")
            }
            XCTAssertEqual(queuedIDs, ["work"])
            XCTAssertTrue(skipped.isEmpty)
            XCTAssertEqual(targetID, "Asia/Tokyo")
            XCTAssertEqual(delaySeconds, 3_600)

            let pending = try XCTUnwrap(h.load(FlintScheduleRule.self).first(where: { $0.id == "work" }))
            XCTAssertEqual(pending.protection?.timeZoneID, "America/New_York", "Old zone must stay active until delay matures")
            XCTAssertNotNil(pending.protection?.pendingEditDelay)

            // Advance 61 minutes (08:01 NY, still idle) and commit matured Edit Delays
            h.advance(3_660)
            XCTAssertTrue(controller.commitPendingEditDelays())
            let matured = try XCTUnwrap(h.load(FlintScheduleRule.self).first(where: { $0.id == "work" }))
            XCTAssertEqual(matured.protection?.timeZoneID, "Asia/Tokyo")
            XCTAssertNil(matured.protection?.pendingEditDelay)
            XCTAssertEqual(h.center.held[.init(matured.activityName)]?.schedule.intervalStart.timeZone?.identifier, "Asia/Tokyo")
        }

        // (b) Unreadable Edit Delay store fails closed (.unavailable, 0 writes)
        do {
            let h = try RuleHarness(); defer { h.clean() }
            h.now = try date("2026-10-26T11:00:00Z")
            let tokyo = try zone("Asia/Tokyo")
            let installed = installSchedules([makeSchedule(id: "work", timeZoneID: "America/New_York")], in: h)[0]
            armEditDelay(.hour1, in: h)
            // Make ledger unavailable after Edit Delay was configured
            h.ledgerAvailable = false

            let controller = FlintSchedulesController(environment: h.environment)
            let outcome = controller.rebaseIdleTimeZone(ruleIDs: ["work"], to: tokyo, origin: .interactive)
            XCTAssertEqual(outcome, .unavailable)

            let after = try XCTUnwrap(h.load(FlintScheduleRule.self).first(where: { $0.id == "work" }))
            XCTAssertEqual(after.protection?.timeZoneID, "America/New_York")
            XCTAssertEqual(after.revision, installed.revision)
            XCTAssertNil(after.protection?.pendingEditDelay)
        }
    }

    // MARK: - TZ-U07: Idle Sleep Mode rule rebase & active Sleep rejection

    func testTZU07IdleSleepRuleRebaseAndActiveSleepRejection() throws {
        let h = try RuleHarness(); defer { h.clean() }
        // Monday 2026-10-26 18:00 UTC = 14:00 America/New_York (Sleep 22:00–07:00 is IDLE)
        h.now = try date("2026-10-26T18:00:00Z")
        let tokyo = try zone("Asia/Tokyo")

        let sleepController = FlintSleepRulesController(environment: h.environment)
        var config = try XCTUnwrap(sleepController.editorSnapshot()).config
        config.enabled = true
        config.sleepAssist = .windDown
        config.morningAssist = .fullAssist
        config.schedule = FlintSchedule(daysOfWeek: [], startHour: 22, startMinute: 0, endHour: 7, endMinute: 0)
        config.nightBreakLevel = .harder
        config.morningBreakLevel = .easy
        XCTAssertEqual(sleepController.save(config, origin: .interactive), .applied)

        // Pin both sleep rules to America/New_York
        var savedSchedules = h.load(FlintScheduleRule.self)
        for idx in savedSchedules.indices {
            savedSchedules[idx].protection?.timeZoneID = "America/New_York"
            FlintRuleOccurrenceClock.observe(&savedSchedules[idx], clock: h.clock)
        }
        XCTAssertTrue(FlintDesiredRules.save(savedSchedules, key: .schedules, to: h.defaults))
        let configBefore = try XCTUnwrap(sleepController.editorSnapshot()).config

        let schedulesController = FlintSchedulesController(environment: h.environment)
        let idleOutcome = schedulesController.rebaseIdleTimeZone(
            ruleIDs: [FlintSleepRulesController.nightID, FlintSleepRulesController.morningID],
            to: tokyo,
            origin: .interactive
        )
        XCTAssertEqual(
            idleOutcome,
            .updated(
                updatedIDs: [FlintSleepRulesController.nightID, FlintSleepRulesController.morningID],
                skipped: [],
                targetTimeZoneID: "Asia/Tokyo"
            )
        )

        let rebased = Dictionary(uniqueKeysWithValues: h.load(FlintScheduleRule.self).map { ($0.id, $0) })
        XCTAssertEqual(rebased[FlintSleepRulesController.nightID]?.protection?.timeZoneID, "Asia/Tokyo")
        XCTAssertEqual(rebased[FlintSleepRulesController.morningID]?.protection?.timeZoneID, "Asia/Tokyo")
        XCTAssertEqual(try XCTUnwrap(sleepController.editorSnapshot()).config, configBefore, "FlintSleepConfig must stay untouched")

        // Now advance into active Sleep window in Asia/Tokyo (2026-10-27 14:00 UTC = 23:00 JST)
        h.advance(to: try date("2026-10-27T14:00:00Z"))
        let london = try zone("Europe/London")
        let activeOutcome = schedulesController.rebaseIdleTimeZone(
            ruleIDs: [FlintSleepRulesController.nightID],
            to: london,
            origin: .interactive
        )
        XCTAssertEqual(
            activeOutcome,
            .noEligibleRules(skipped: [.init(ruleID: FlintSleepRulesController.nightID, reason: .becameActive)])
        )
        let afterActive = Dictionary(uniqueKeysWithValues: h.load(FlintScheduleRule.self).map { ($0.id, $0) })
        XCTAssertEqual(afterActive[FlintSleepRulesController.nightID]?.protection?.timeZoneID, "Asia/Tokyo")
    }

    // MARK: - TZ-U08: Daily/open counters & elapsed locks untouched

    func testTZU08DailyOpenLimitsAndElapsedLocksUntouched() throws {
        let h = try RuleHarness(); defer { h.clean() }
        h.now = try date("2026-10-26T11:00:00Z")
        let tokyo = try zone("Asia/Tokyo")

        let idleSchedule = makeSchedule(id: "work", timeZoneID: "America/New_York")
        _ = installSchedules([idleSchedule], in: h)

        var limit = FlintLimitRule(
            id: "limit-social",
            name: "Social",
            thresholdMinutes: 30,
            enabled: true,
            protection: FlintRuleProtection(timeZoneID: "America/New_York")
        )
        let limitOccurrence = limit.templateOccurrence(at: h.now)
        limit.protection?.occurrence = limitOccurrence
        FlintRuleOccurrenceClock.observe(&limit, clock: h.clock)
        XCTAssertTrue(FlintDesiredRules.save([limit], key: .limits, to: h.defaults))

        // Persist real spent daily time-limit threshold observation in h.defaults
        FlintLimitThresholds.markReached(limit, at: h.now, in: h.defaults, clock: h.clock)
        XCTAssertTrue(FlintLimitThresholds.hasReached(limit, at: h.now, in: h.defaults, clock: h.clock))
        let thresholdBytesBefore = try XCTUnwrap(
            h.defaults.ruleObject(FlintLimitThresholds.observationKey) as? Data
        )

        var openLimit = FlintOpenLimitRule(
            id: "open-news",
            name: "News",
            opensAllowed: 5,
            enabled: true,
            protection: FlintRuleProtection(timeZoneID: "America/New_York")
        )
        let openLimitOccurrence = openLimit.templateOccurrence(at: h.now)
        openLimit.protection?.occurrence = openLimitOccurrence
        FlintRuleOccurrenceClock.observe(&openLimit, clock: h.clock)
        XCTAssertTrue(FlintDesiredRules.save([openLimit], key: .openLimits, to: h.defaults))

        // Persist real spent open count in h.defaults ("flint.openLimit.state")
        let (openStateBefore, verdict) = FlintOpenLimit.requestOpen(
            "app-key",
            opensAllowed: 5,
            in: FlintOpenLimitState(dayStart: h.now, counts: [:]),
            now: h.now
        )
        XCTAssertEqual(verdict, .granted(count: 1, remaining: 4))
        let openStateKey = "flint.openLimit.state"
        let openStateBytesBefore = try JSONEncoder().encode(openStateBefore)
        h.defaults.set(openStateBytesBefore, forKey: openStateKey)

        // Persist a real active Focus Session in h.defaults ("flint.activeSession")
        let activeSessionBefore = FlintActiveSession(
            id: "active-session-tz",
            name: "Deep Focus",
            startedAt: h.now.addingTimeInterval(-900),
            endsAt: h.now.addingTimeInterval(2_700),
            breakLevel: .hardcore,
            monitorName: "flint.session.tz",
            monotonicStart: h.monotonic - 900,
            bootSessionID: h.boot,
            plannedDuration: 3_600
        )
        let activeSessionKey = "flint.activeSession"
        let activeSessionBytesBefore = try JSONEncoder().encode(activeSessionBefore)
        h.defaults.set(activeSessionBytesBefore, forKey: activeSessionKey)
        XCTAssertTrue(h.defaults.synchronize())

        // Persist a real cooling FlintUsageCooldownRule and a used Emergency Pass in h.ledger
        let instantNow = FlintLedgerInstant(clock: h.clock)
        let emptySelectionData = try JSONEncoder().encode(FamilyActivitySelection())
        var cooldownRule = FlintUsageCooldownRule(
            id: "cd-social",
            name: "Social Cooldown",
            selectionData: emptySelectionData,
            usageMinutes: 15,
            cooldownMinutes: 30,
            enabled: true,
            now: instantNow
        )
        cooldownRule.cooling = true
        cooldownRule.cooldownEnd = h.now.addingTimeInterval(1_200)
        cooldownRule.carried = 600
        cooldownRule.pending = false

        var expectedPass = FlintLedgerState.Pass()
        expectedPass.usage = .used
        expectedPass.cooldownRemaining = 43_200
        expectedPass.recoveryRemaining = 300
        expectedPass.checkpoint = instantNow
        expectedPass.lastOperationID = "op-emergency-pass-tz"

        _ = try h.ledger.transaction { state in
            state.usageCooldowns = FlintUsageCooldownState(rules: [cooldownRule])
            state.pass = expectedPass
        }.get()
        let ledgerStateBefore = try h.ledger.read().get()
        let ledgerBytesBefore = try Data(contentsOf: h.ledger.fileURL)

        // Attempt to pass schedule + limit + open limit + cooldown IDs to rebaseIdleTimeZone
        let controller = FlintSchedulesController(environment: h.environment)
        let outcome = controller.rebaseIdleTimeZone(
            ruleIDs: ["work", "limit-social", "open-news", "cd-social"],
            to: tokyo,
            origin: .interactive
        )
        XCTAssertEqual(
            outcome,
            .updated(
                updatedIDs: ["work"],
                skipped: [
                    .init(ruleID: "limit-social", reason: .notFound),
                    .init(ruleID: "open-news", reason: .notFound),
                    .init(ruleID: "cd-social", reason: .notFound),
                ],
                targetTimeZoneID: "Asia/Tokyo"
            )
        )

        // Daily limit, open limit, threshold mark, open state, active session, cooldown, and Emergency Pass are byte-for-byte untouched
        let reloadedLimit = try XCTUnwrap(h.load(FlintLimitRule.self).first(where: { $0.id == "limit-social" }))
        let reloadedOpen = try XCTUnwrap(h.load(FlintOpenLimitRule.self).first(where: { $0.id == "open-news" }))
        XCTAssertEqual(reloadedLimit.protection?.timeZoneID, "America/New_York")
        XCTAssertEqual(reloadedLimit.thresholdMinutes, 30)
        XCTAssertEqual(reloadedOpen.protection?.timeZoneID, "America/New_York")
        XCTAssertEqual(reloadedOpen.opensAllowed, 5)

        XCTAssertEqual(
            h.defaults.ruleObject(FlintLimitThresholds.observationKey) as? Data,
            thresholdBytesBefore
        )
        XCTAssertTrue(FlintLimitThresholds.hasReached(reloadedLimit, at: h.now, in: h.defaults, clock: h.clock))

        let openStateBytesAfter = try XCTUnwrap(h.defaults.data(forKey: openStateKey))
        XCTAssertEqual(openStateBytesAfter, openStateBytesBefore)
        let openStateAfter = try JSONDecoder().decode(FlintOpenLimitState.self, from: openStateBytesAfter)
        XCTAssertEqual(openStateAfter, openStateBefore)
        XCTAssertEqual(FlintOpenLimit.count("app-key", in: openStateAfter, now: h.now), 1)

        let activeSessionBytesAfter = try XCTUnwrap(h.defaults.data(forKey: activeSessionKey))
        XCTAssertEqual(activeSessionBytesAfter, activeSessionBytesBefore)
        let activeSessionAfter = try JSONDecoder().decode(FlintActiveSession.self, from: activeSessionBytesAfter)
        XCTAssertEqual(activeSessionAfter, activeSessionBefore)

        let ledgerBytesAfter = try Data(contentsOf: h.ledger.fileURL)
        XCTAssertEqual(ledgerBytesAfter, ledgerBytesBefore)
        let ledgerStateAfter = try h.ledger.read().get()
        XCTAssertEqual(ledgerStateAfter, ledgerStateBefore)
        XCTAssertEqual(ledgerStateAfter.usageCooldowns?.rules, [cooldownRule])
        XCTAssertEqual(ledgerStateAfter.pass, expectedPass)
    }

    // MARK: - TZ-U09: Dismiss-per-zone persistence

    func testTZU09DismissPerZonePersistenceAndRollover() throws {
        let suiteName = "flint.test.travelTimeZone.dismiss.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let rule = makeSchedule(id: "work", timeZoneID: "America/New_York")
        let tokyoSummary = FlintTravelTimeZoneSummary.evaluate(
            schedules: [rule],
            limits: [],
            openLimits: [],
            currentTimeZone: try zone("Asia/Tokyo")
        )
        let londonSummary = FlintTravelTimeZoneSummary.evaluate(
            schedules: [rule],
            limits: [],
            openLimits: [],
            currentTimeZone: try zone("Europe/London")
        )

        XCTAssertTrue(tokyoSummary.shouldShowBanner(in: defaults))
        XCTAssertNil(FlintTravelTimeZoneDismissal.dismissedZoneID(in: defaults))

        // Dismiss in Tokyo -> suppresses in Tokyo only
        FlintTravelTimeZoneDismissal.dismiss(for: "Asia/Tokyo", in: defaults)
        XCTAssertEqual(defaults.string(forKey: "flint.travelTimeZone.dismissedZoneID"), "Asia/Tokyo")
        XCTAssertTrue(FlintTravelTimeZoneDismissal.isDismissed(for: "Asia/Tokyo", in: defaults))
        XCTAssertFalse(tokyoSummary.shouldShowBanner(in: defaults))

        // Traveling to London -> banner automatically re-shows
        XCTAssertFalse(FlintTravelTimeZoneDismissal.isDismissed(for: "Europe/London", in: defaults))
        XCTAssertTrue(londonSummary.shouldShowBanner(in: defaults))
    }

    // MARK: - TZ-U10: Spoken & display timezone formatting + presentation copy

    func testTZU10SpokenAndDisplayTimeZoneFormattingAndPresentationCopy() {
        let english = Locale(identifier: "en_US")

        XCTAssertEqual(FlintTimeZoneFormatting.displayCityName("America/New_York"), "New York")
        XCTAssertEqual(FlintTimeZoneFormatting.displayCityName("Asia/Tokyo"), "Tokyo")
        XCTAssertEqual(FlintTimeZoneFormatting.displayCityName("America/Argentina/Buenos_Aires"), "Buenos Aires")
        XCTAssertEqual(FlintTimeZoneFormatting.displayCityName("UTC"), "UTC")
        XCTAssertEqual(FlintTimeZoneFormatting.displayCityName("Invalid/Fake_Zone"), "Fake Zone")
        XCTAssertEqual(FlintTimeZoneFormatting.displayCityName(""), "")
        XCTAssertEqual(FlintTimeZoneFormatting.displayCityName("///"), "")
        XCTAssertEqual(FlintTimeZoneFormatting.spokenName("///", locale: english), "")
        XCTAssertEqual(FlintTimeZoneFormatting.spokenName(" / _ / ", locale: english), "")
        XCTAssertEqual(FlintTimeZoneFormatting.spokenName("Not/A_Real_Zone", locale: english), "Not, A Real Zone")

        let samples = [
            "America/New_York",
            "Asia/Tokyo",
            "Europe/London",
            "America/Argentina/Buenos_Aires",
            "Not/A_Real_Zone",
            "///",
            "",
        ]
        for id in samples {
            let spoken = FlintTimeZoneFormatting.spokenName(id, locale: english)
            let city = FlintTimeZoneFormatting.displayCityName(id)
            XCTAssertFalse(spoken.contains("/"), "Spoken name for \(id) contained '/': \(spoken)")
            XCTAssertFalse(spoken.contains("_"), "Spoken name for \(id) contained '_': \(spoken)")
            XCTAssertFalse(city.contains("/"), "Display city for \(id) contained '/': \(city)")
            XCTAssertFalse(city.contains("_"), "Display city for \(id) contained '_': \(city)")
            XCTAssertEqual(SleepPresentation.spokenTimeZoneName(id, locale: english), spoken)
        }

        XCTAssertEqual(
            RuleResetDescription.message(timeZoneID: "America/New_York"),
            "Resets at midnight in New York time. Other blocks can still apply."
        )

        // Presentation copy & VoiceOver feedback checks
        let mismatch = FlintTravelTimeZoneSummary.Mismatch(
            currentTimeZoneID: "Asia/Tokyo",
            rules: [
                .init(id: "s1", name: "Work", kind: .schedule, savedTimeZoneID: "America/New_York", disposition: .idleEligible),
                .init(id: "l1", name: "Social", kind: .dailyLimit, savedTimeZoneID: "America/New_York", disposition: .lockedDailyMetering),
            ]
        )
        XCTAssertEqual(FlintTimeZonePresentation.bannerTitle(for: mismatch), "Time zone changed to Tokyo")
        XCTAssertEqual(
            FlintTimeZonePresentation.bannerBody(for: mismatch),
            "Your iPhone is in Tokyo time. 2 rules still follow New York time. Active sessions, cooldowns, and Emergency Pass always keep real elapsed time."
        )
        XCTAssertEqual(FlintTimeZonePresentation.bannerPrimaryActionTitle(for: mismatch), "Review & update idle rules")
        XCTAssertEqual(
            FlintTimeZonePresentation.confirmButtonTitle(
                selectedCount: 1,
                currentTimeZoneID: "Asia/Tokyo",
                editDelayState: .absent
            ),
            "Update 1 idle schedule to Tokyo time"
        )
        XCTAssertEqual(
            FlintTimeZonePresentation.confirmButtonTitle(
                selectedCount: 2,
                currentTimeZoneID: "Asia/Tokyo",
                editDelayState: .loaded(FlintEditDelayConfig(duration: .hour1))
            ),
            "Queue update for 2 idle schedules"
        )
        XCTAssertEqual(
            FlintTimeZonePresentation.editDelayNotice(for: .loaded(FlintEditDelayConfig(duration: .hour1))),
            "Edit Delay is on. Updates will wait 1 hour before taking effect."
        )

        let partial = FlintTimeZonePresentation.outcomeFeedback(
            for: .updated(
                updatedIDs: ["s1"],
                skipped: [.init(ruleID: "s2", reason: .becameActive)],
                targetTimeZoneID: "Asia/Tokyo"
            ),
            locale: english
        )
        XCTAssertEqual(partial.message, "Updated 1. 1 became active and stayed on saved time.")
        XCTAssertFalse(partial.shouldDismissSheet)

        let queuedFeedback = FlintTimeZonePresentation.outcomeFeedback(
            for: .queued(
                queuedIDs: ["s1"],
                skipped: [],
                targetTimeZoneID: "Asia/Tokyo",
                delaySeconds: 3_600,
                until: Date()
            ),
            locale: english
        )
        XCTAssertEqual(queuedFeedback.message, "Edit Delay started for 1 schedule. Ready in 1 hour.")
        XCTAssertTrue(queuedFeedback.shouldDismissSheet)

        let unavailableFeedback = FlintTimeZonePresentation.outcomeFeedback(for: .unavailable, locale: english)
        XCTAssertEqual(unavailableFeedback.message, FlintTimeZonePresentation.unavailableMessage)
        XCTAssertTrue(unavailableFeedback.isError)
        XCTAssertFalse(unavailableFeedback.shouldDismissSheet)
    }
}
