import XCTest
import DeviceActivity
import ManagedSettings
@testable import FlintCore

final class FlintProtectionRecoverySafetyTests: XCTestCase {
    func testUnreadableRuleStoresPreserveEveryLayerAndRecordUnavailable() throws {
        try withDefaults { defaults in
            let unreadable: [Any] = [Data("{partial".utf8), "wrong stored type"]
            for value in unreadable {
                for key in FlintDesiredRules.Key.allCases { defaults.set(value, forKey: key.rawValue) }
                let center = FakeActivityCenter()
                let names = ["flint.rule.keep", "flint.limit.keep", "flint.openLimit.keep"]
                for name in names { center.held[.init(name)] = activity(name) }
                var cleared: [String] = []
                var reports: [String: FlintArmingHealth.DomainReport] = [:]
                let env = FlintRuleReloadEnvironment(defaults: defaults, center: center,
                    clearStore: { cleared.append($0) }, applyOpenShield: { _ in XCTFail("unreadable intent must not apply"); return false },
                    record: { reports[$0] = $1 }, existingWebStores: { false })
                _ = FlintSchedulesController(environment: env).reload()
                FlintLimitsController(environment: env).reload()
                FlintOpenLimitsController(environment: env).reload()
                // Editing must not turn an unavailable source into an authoritative array.
                _ = FlintSchedulesController(environment: env).upsert(.init(name: "New",
                    schedule: .init(startHour: 9, endHour: 17), allowListMode: true))
                FlintLimitsController(environment: env).delete("keep", revision: 0)
                FlintOpenLimitsController(environment: env).upsert(.init(name: "New", opensAllowed: 2))
                XCTAssertEqual(Set(center.activities.map(\.rawValue)), Set(names))
                XCTAssertTrue(center.starts.isEmpty)
                XCTAssertTrue(center.stops.isEmpty)
                XCTAssertTrue(cleared.isEmpty)
                XCTAssertEqual(Set(reports.keys), ["schedules", "limits", "openLimits"])
                for (domain, report) in reports {
                    XCTAssertEqual(report.attempted, 0)
                    XCTAssertNil(report.observed)
                    if domain == "schedules" {
                        XCTAssertEqual(report.failures.first?.reason, FlintArmingHealth.scheduleReadFailure)
                    } else {
                        XCTAssertTrue(report.failures.first?.reason.contains("unavailable") == true)
                    }
                }
            }
        }
    }

    func testDecodedEmptyArraysAuthorizeOnlyTheirOwnPruning() throws {
        try withDefaults { defaults in
            for key in FlintDesiredRules.Key.allCases { defaults.set(Data("[]".utf8), forKey: key.rawValue) }
            let center = FakeActivityCenter()
            let names = ["flint.rule.old", "flint.limit.old", "flint.openLimit.old", "flint.session.keep"]
            for name in names { center.held[.init(name)] = activity(name) }
            var cleared: [String] = []
            let env = FlintRuleReloadEnvironment(defaults: defaults, center: center,
                clearStore: { cleared.append($0) }, applyOpenShield: { _ in XCTFail(); return false }, record: { _, _ in }, existingWebStores: { false })
            _ = FlintSchedulesController(environment: env).reload()
            FlintLimitsController(environment: env).reload()
            FlintOpenLimitsController(environment: env).reload()
            XCTAssertEqual(center.activities.map(\.rawValue), ["flint.session.keep"])
            XCTAssertEqual(Set(cleared), ["flint.old", "flintL.old", "flintO.old"])
            XCTAssertEqual(center.stops.count, 3)
        }
    }

    func testFailedEncodingPreservesTheAuthoritativeArrayInsteadOfRemovingItsKey() throws {
        enum EncodingRefusal: Error { case refused }
        try withDefaults { defaults in
            let rule = FlintScheduleRule(name: "Keep", schedule: .init(startHour: 9, endHour: 17), allowListMode: true)
            XCTAssertTrue(FlintDesiredRules.save([rule], key: .schedules, to: defaults))
            let originalData = defaults.data(forKey: FlintDesiredRules.Key.schedules.rawValue)
            XCTAssertFalse(FlintDesiredRules.save([rule], key: .schedules, to: defaults,
                encode: { _ in throw EncodingRefusal.refused }))
            XCTAssertEqual(defaults.data(forKey: FlintDesiredRules.Key.schedules.rawValue), originalData)
            XCTAssertEqual(FlintDesiredRules.load(FlintScheduleRule.self, key: .schedules, from: defaults), [rule])
            XCTAssertTrue(FlintDesiredRules.save([FlintScheduleRule](), key: .schedules, to: defaults))
            XCTAssertEqual(FlintDesiredRules.load(FlintScheduleRule.self, key: .schedules, from: defaults), [])
        }
    }

    func testRefusedReplacementRetainsLastGoodProtectionInEveryNamespace() {
        for prefix in ["flint.rule.", "flint.limit.", "flint.openLimit."] {
            let center = FakeActivityCenter()
            let name = prefix + "keep"
            let previous = activity(name, hour: 9)
            center.held[.init(name)] = previous
            center.refused = [name]
            var cleared = false
            let report = FlintActivityRegistration.reconcile([activity(name, hour: 10)], prefix: prefix,
                enabled: 1, validationFailures: [], center: center, defaults: nil, onRemove: { _ in cleared = true })
            XCTAssertFalse(cleared)
            XCTAssertTrue(center.stops.isEmpty)
            XCTAssertEqual(center.schedule(for: .init(name)), previous.schedule)
            XCTAssertEqual(report.armed, 0)
            XCTAssertEqual(report.observed, 0)
            XCTAssertEqual(report.failures.count, 1)
        }
    }

    func testMissingRefusedFiniteRegistrationClearsOnceAfterItsPinnedWindowEnd() throws {
        try withDefaults { defaults in
            let end = Date(timeIntervalSinceReferenceDate: 12345)
            for prefix in ["flint.rule.", "flint.limit."] {
                let center = FakeActivityCenter()
                let name = prefix + "missing"
                center.refused = [name]
                var request = activity(name)
                request.retainedUntil = end
                var cleared: [String] = []
                let reconcile = { (now: Date) in
                    FlintActivityRegistration.reconcile([request], prefix: prefix, enabled: 1,
                        validationFailures: [], center: center, defaults: defaults, now: now,
                        onRemove: { cleared.append($0) })
                }
                XCTAssertEqual(reconcile(end.addingTimeInterval(-60)).failures.count, 1)
                XCTAssertTrue(cleared.isEmpty, "retain last-good finite protection before its end")
                // A subsequent day must not push a failed repair's stored end forward forever.
                request.retainedUntil = end.addingTimeInterval(86400)
                let expired = reconcile(end.addingTimeInterval(60))
                XCTAssertEqual(cleared, [name])
                XCTAssertEqual(expired.failures.count, 1, "one row combines refusal and cleanup details")
                XCTAssertTrue(expired.failures.contains { $0.reason.contains("retained shield was cleared") })
                _ = reconcile(end.addingTimeInterval(120))
                XCTAssertEqual(cleared, [name], "clear once per abandoned registration episode")
                XCTAssertEqual(expired.armed, 0)
            }
            let center = FakeActivityCenter()
            let open = activity("flint.openLimit.noExpiry")
            center.refused = [open.name]
            _ = FlintActivityRegistration.reconcile([open], prefix: "flint.openLimit.", enabled: 1,
                validationFailures: [], center: center, defaults: defaults, now: end.addingTimeInterval(86400),
                onRemove: { _ in XCTFail("Open Limits have no finite expiry") })
        }
    }

    func testFiniteWindowEndIncludesOvernightAndWeekdayGate() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let mondayNight = try XCTUnwrap(calendar.date(from: .init(year: 2026, month: 10, day: 26, hour: 23)))
        let tuesdayEnd = try XCTUnwrap(calendar.date(from: .init(year: 2026, month: 10, day: 27, hour: 6)))
        let end = { (now: Date) in
            FlintRetainedProtection.windowEnd(startHour: 22, startMinute: 0, endHour: 6, endMinute: 0,
                daysOfWeek: [2], now: now, calendar: calendar)
        }
        XCTAssertEqual(end(mondayNight), tuesdayEnd)
        XCTAssertEqual(end(tuesdayEnd.addingTimeInterval(6 * 3600)), tuesdayEnd)
        XCTAssertLessThan(end(mondayNight.addingTimeInterval(-2 * 3600)), mondayNight,
                          "outside this week's window, an abandoned shield's last window already ended")
    }

    func testSemanticNormalizationAndPersistedDefinitionPreventRestartChurn() throws {
        try withDefaults { defaults in
            let center = FakeActivityCenter()
            let name = "flint.limit.normalized"
            let app: ApplicationToken = try fictionalRuleToken("norm-app")
            var request = activity(name)
            request.events = [.init("budget"): limitEvent(apps: [app], threshold: .init(minute: 60), includesPastActivity: true)]
            var startComponents = DateComponents(hour: 9, minute: 0, second: 0)
            startComponents.calendar = Calendar(identifier: .gregorian)
            startComponents.timeZone = TimeZone(secondsFromGMT: 0)
            var thresholdComponents = DateComponents(hour: 1, minute: 0, second: 0, nanosecond: 0)
            thresholdComponents.calendar = Calendar(identifier: .gregorian)
            thresholdComponents.timeZone = TimeZone(secondsFromGMT: 0)
            let normalizedEvents: [DeviceActivityEvent.Name: DeviceActivityEvent] = [
                .init("budget"): limitEvent(apps: [app], threshold: thresholdComponents, includesPastActivity: true),
            ]
            center.held[.init(name)] = .init(name: name,
                schedule: .init(intervalStart: startComponents, intervalEnd: .init(hour: 17, minute: 0, second: 0), repeats: true),
                events: normalizedEvents)
            let reconcile = {
                FlintActivityRegistration.reconcile([request], prefix: "flint.limit.", enabled: 1,
                    validationFailures: [], center: center, defaults: defaults)
            }
            XCTAssertEqual(reconcile().observed, 1)
            XCTAssertTrue(center.starts.isEmpty)
            // A further OS schedule representation difference still avoids restart churn when
            // the live usage event identity remains intact (including 1h vs 60m normalization).
            var shiftedSchedule = activity(name, hour: 8)
            shiftedSchedule.events = normalizedEvents
            center.held[.init(name)] = shiftedSchedule
            XCTAssertEqual(reconcile().observed, 1)
            XCTAssertTrue(center.starts.isEmpty)
            request.events = [.init("budget"): limitEvent(apps: [app], threshold: .init(minute: 90), includesPastActivity: true)]
            XCTAssertEqual(reconcile().attempted, 1, "a real desired edit still registers")
        }
    }

    func testPersistedLimitDefinitionStillVerifiesLiveEventAndPerformsOneBoundedRepair() throws {
        let appA: ApplicationToken = try fictionalRuleToken("persisted-app-a")
        let appB: ApplicationToken = try fictionalRuleToken("persisted-app-b")
        let catA: ActivityCategoryToken = try fictionalRuleToken("persisted-cat-a")
        let webA: WebDomainToken = try fictionalRuleToken("persisted-web-a")
        let name = "flint.limit.persisted"
        let eventName = DeviceActivityEvent.Name("flint.limitEvent.persisted")
        let expectedEvent = limitEvent(apps: [appA], categories: [catA], webDomains: [webA],
                                       threshold: .init(minute: 60), includesPastActivity: true)

        var driftedCases: [(String, [DeviceActivityEvent.Name: DeviceActivityEvent])] = [
            ("absent-event", [:]),
            ("substituted-event", [.init("flint.limitEvent.wrong"): expectedEvent]),
            ("wrong-budget", [eventName: limitEvent(apps: [appA], categories: [catA], webDomains: [webA],
                                                    threshold: .init(minute: 45), includesPastActivity: true)]),
            ("wrong-selection", [eventName: limitEvent(apps: [appB], categories: [catA], webDomains: [webA],
                                                       threshold: .init(minute: 60), includesPastActivity: true)]),
        ]
        if #available(iOS 17.4, *) {
            driftedCases.append(("includesPastActivity-false", [
                eventName: DeviceActivityEvent(applications: [appA], categories: [catA], webDomains: [webA],
                                               threshold: .init(minute: 60), includesPastActivity: false),
            ]))
        }

        for (label, driftedEvents) in driftedCases {
            try withDefaults { defaults in
                let center = FakeActivityCenter()
                var request = activity(name)
                request.events = [eventName: expectedEvent]
                center.held[.init(name)] = request

                // Pass 1: seed persisted definition with a healthy live registration.
                let seeded = FlintActivityRegistration.reconcile(
                    [request], prefix: "flint.limit.", enabled: 1, validationFailures: [],
                    center: center, defaults: defaults
                )
                XCTAssertEqual(seeded.observed, 1, label)
                XCTAssertTrue(center.starts.isEmpty, label)
                XCTAssertEqual(FlintActivityDefinition.load(from: defaults)[name], request.definition, label)

                // Drift live events while keeping activity name, schedule, and persisted definition intact.
                center.held[.init(name)]?.events = driftedEvents

                // Pass 2: persisted-definition hit must NOT hide live event drift; perform one bounded repair.
                let repaired = FlintActivityRegistration.reconcile(
                    [request], prefix: "flint.limit.", enabled: 1, validationFailures: [],
                    center: center, defaults: defaults
                )
                XCTAssertEqual(repaired.attempted, 1, "one bounded repair for \(label)")
                XCTAssertEqual(repaired.observed, 1, label)
                XCTAssertTrue(repaired.failures.isEmpty, label)
                XCTAssertEqual(center.starts, [name], label)

                // Pass 3: no churn once repaired.
                let steady = FlintActivityRegistration.reconcile(
                    [request], prefix: "flint.limit.", enabled: 1, validationFailures: [],
                    center: center, defaults: defaults
                )
                XCTAssertEqual(steady.attempted, 0, "no restart churn after repair (\(label))")
                XCTAssertEqual(steady.observed, 1, label)
                XCTAssertEqual(center.starts, [name], label)
            }
        }
    }

    func testFailedLimitEventRepairPreservesFinitePredecessorWithoutEarlyClearOrStop() throws {
        let app: ApplicationToken = try fictionalRuleToken("predecessor-app")
        let end = Date(timeIntervalSinceReferenceDate: 50_000)
        let oldEvent = DeviceActivityEvent.Name("flint.limitEvent.rule1.i00000000000000000000000000000001.r1")
        let newEvent = DeviceActivityEvent.Name("flint.limitEvent.rule1.i00000000000000000000000000000001.r2")
        let oldName = "flint.limit.rule1.i00000000000000000000000000000001.r1"
        let newName = "flint.limit.rule1.i00000000000000000000000000000001.r2"

        // Case A: Different-name replacement fails because startMonitoring drops the live event or throws.
        for throwOnStart in [false, true] {
            try withDefaults { defaults in
                let center = FakeActivityCenter()
                var predecessor = activity(oldName)
                predecessor.events = [oldEvent: limitEvent(apps: [app], threshold: .init(minute: 30), includesPastActivity: true)]
                center.held[.init(oldName)] = predecessor

                var successor = activity(newName)
                successor.events = [newEvent: limitEvent(apps: [app], threshold: .init(minute: 45), includesPastActivity: true)]
                successor.retainedUntil = end

                if throwOnStart {
                    center.refused = [newName]
                } else {
                    center.onStartEvents = { _, _ in [:] }
                }

                var cleared: [String] = []
                let report = FlintActivityRegistration.reconcile(
                    [successor], prefix: "flint.limit.", enabled: 1, validationFailures: [],
                    center: center, defaults: defaults, now: end.addingTimeInterval(-60),
                    onRemove: { cleared.append($0) }
                )
                XCTAssertEqual(report.attempted, 1)
                XCTAssertEqual(report.observed, 0)
                XCTAssertEqual(report.failures.count, 1)
                XCTAssertTrue(center.stops.isEmpty, "failed replacement must not stop finite predecessor")
                XCTAssertTrue(cleared.isEmpty, "failed replacement must not clear finite predecessor early")
                XCTAssertNotNil(center.held[.init(oldName)], "predecessor must remain active in iOS")
            }
        }

        // Case B: Same-name persisted-definition hit with missing live event and failed repair (throw or hideAccepted).
        for useHideAccepted in [false, true] {
            try withDefaults { defaults in
                let center = FakeActivityCenter()
                let sameName = "flint.limit.samePredecessor"
                let eventKey = DeviceActivityEvent.Name("flint.limitEvent.samePredecessor")
                var request = activity(sameName)
                request.events = [eventKey: limitEvent(apps: [app], threshold: .init(minute: 30), includesPastActivity: true)]
                request.retainedUntil = end
                center.held[.init(sameName)] = request

                XCTAssertEqual(FlintActivityRegistration.reconcile(
                    [request], prefix: "flint.limit.", enabled: 1, validationFailures: [],
                    center: center, defaults: defaults, now: end.addingTimeInterval(-120)
                ).observed, 1)

                // Live event disappears while the finite schedule still exists in iOS.
                center.held[.init(sameName)]?.events = [:]
                if useHideAccepted {
                    center.hideAccepted = true
                } else {
                    center.refused = [sameName]
                }

                var cleared: [String] = []
                let failed = FlintActivityRegistration.reconcile(
                    [request], prefix: "flint.limit.", enabled: 1, validationFailures: [],
                    center: center, defaults: defaults, now: end.addingTimeInterval(-60),
                    onRemove: { cleared.append($0) }
                )
                XCTAssertEqual(failed.attempted, 1, "one bounded repair attempt")
                XCTAssertEqual(failed.observed, 0)
                XCTAssertEqual(failed.failures.count, 1)
                XCTAssertTrue(center.stops.isEmpty)
                XCTAssertTrue(cleared.isEmpty, "surviving finite schedule keeps its shield until end")

                // Subsequent reconcile still refuses to trust the persisted definition while live events stay missing.
                let retry = FlintActivityRegistration.reconcile(
                    [request], prefix: "flint.limit.", enabled: 1, validationFailures: [],
                    center: center, defaults: defaults, now: end.addingTimeInterval(-30),
                    onRemove: { cleared.append($0) }
                )
                XCTAssertEqual(retry.attempted, 1)
                XCTAssertEqual(retry.observed, 0)
                XCTAssertEqual(retry.failures.count, 1)
                XCTAssertTrue(cleared.isEmpty)
            }
        }
    }

    func testScheduleUpgradeBaselineAndMetadataEditsDoNotRestartButFailedEditRetainsBaseline() throws {
        try withDefaults { defaults in
            let original = FlintScheduleRule(id: "x", name: "Original", schedule: .init(startHour: 9, endHour: 17),
                allowListMode: true, protection: .init(timeZoneID: "UTC"))
            let center = FakeActivityCenter()
            center.held[.init(original.monitorName)] = activity(original.monitorName)
            var report = FlintArmingHealth.DomainReport(enabled: 0, attempted: 0, armed: 0, failures: [])
            let env = FlintRuleReloadEnvironment(defaults: defaults, center: center,
                clearStore: { _ in XCTFail("no removal or invalid selection") }, applyOpenShield: { _ in XCTFail(); return false },
                record: { _, value in report = value }, clock: fixedClock, existingWebStores: { false })
            let controller = FlintSchedulesController(environment: env)
            defaults.set(try JSONEncoder().encode([original]), forKey: FlintDesiredRules.Key.schedules.rawValue)
            XCTAssertTrue(controller.reload().isEmpty)
            XCTAssertTrue(center.starts.isEmpty, "seed upgrade baseline without restarting a matching native schedule")
            var baseline = FlintScheduleRegistrationState.load(from: defaults)[original.monitorName]
            XCTAssertNotNil(baseline?.protection?.timeAnchor)
            baseline?.protection?.timeAnchor = nil
            XCTAssertEqual(baseline?.ignoringOccurrence, Optional(original.ignoringOccurrence))
            var edited = original
            edited.name = "Renamed"
            edited.breakLevel = .harder
            try defaults.replacePairField("rules", with: JSONEncoder().encode([edited]))
            XCTAssertTrue(controller.reload().isEmpty)
            XCTAssertTrue(center.starts.isEmpty, "metadata edits do not reset monitoring")
            let lastGood = edited
            edited.schedule.daysOfWeek = [2]
            try defaults.replacePairField("rules", with: JSONEncoder().encode([edited]))
            center.refused = [edited.monitorName]
            XCTAssertEqual(controller.reload().count, 1)
            XCTAssertEqual(report.armed, 0)
            var retained = FlintScheduleRegistrationState.load(from: defaults)[original.monitorName]
            XCTAssertNotNil(retained?.protection?.timeAnchor)
            retained?.protection?.timeAnchor = nil
            XCTAssertEqual(retained?.ignoringOccurrence, Optional(lastGood.ignoringOccurrence))
            XCTAssertEqual(controller.reload().count, 1)
            XCTAssertEqual(center.starts.count, 2, "a refused edit must retry instead of adopting a false baseline")
        }
    }

    @MainActor
    func testOpenLimitLiveLayerUsesGrantAwareApplyForEveryTriggerAndPreservesRefusedLaunchShield() async throws {
        let suite = "flint.tests.openLayer.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let rule = FlintOpenLimitRule(id: "open", name: "Open", opensAllowed: 2)
        FlintOpenLimitRule.saveAll([rule], to: defaults)
        let center = FakeActivityCenter()
        var applied = 0
        var cleared = 0
        var report = FlintArmingHealth.DomainReport(enabled: 0, attempted: 0, armed: 0, failures: [])
        let env = FlintRuleReloadEnvironment(defaults: defaults, center: center,
            clearStore: { _ in cleared += 1 }, applyOpenShield: { _ in applied += 1; return true }, record: { _, value in report = value }, existingWebStores: { false })
        let controller = FlintOpenLimitsController(environment: env, selectionIssue: { _ in nil })
        let layer = FlintOpenLimitProtectionLayer { reapply in
            controller.reload(reapplyShields: reapply)
            return report
        }
        for trigger in FlintProtectionTrigger.allCases where trigger != .launch {
            _ = try await layer.reconcile(trigger: trigger)
        }
        XCTAssertEqual(applied, FlintProtectionTrigger.allCases.count - 1,
                       "B5 apply is grant-aware; every observed trigger must restore expired/legacy releases")
        _ = try await layer.reconcile(trigger: .launch)
        XCTAssertEqual(applied, FlintProtectionTrigger.allCases.count)
        // Force an actual replacement refusal; the existing shield is last-good protection.
        center.held[.init(rule.activityName)] = activity(rule.activityName, hour: 8)
        FlintActivityDefinition.save([:], to: defaults)
        center.refused = [rule.activityName]
        let failed = try await layer.reconcile(trigger: .launch)
        XCTAssertEqual(applied, FlintProtectionTrigger.allCases.count)
        XCTAssertEqual(cleared, 0)
        XCTAssertTrue(center.stops.isEmpty)
        XCTAssertEqual(failed.failures.count, 1)
    }

    private var fixedClock: FlintClock {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let now = calendar.date(from: DateComponents(year: 2026, month: 1, day: 15, hour: 3))!
        return FlintClock(now: { now }, monotonic: { 50_000 }, bootSessionID: { "boot-fixed" },
            calendar: { calendar })
    }

    private func activity(_ name: String, hour: Int = 9) -> FlintActivityRegistration {
        .init(name: name, schedule: .init(intervalStart: .init(hour: hour), intervalEnd: .init(hour: 17), repeats: true))
    }

    private func limitEvent(
        apps: Set<ApplicationToken> = [],
        categories: Set<ActivityCategoryToken> = [],
        webDomains: Set<WebDomainToken> = [],
        threshold: DateComponents,
        includesPastActivity: Bool
    ) -> DeviceActivityEvent {
        if #available(iOS 17.4, *) {
            return DeviceActivityEvent(
                applications: apps, categories: categories, webDomains: webDomains,
                threshold: threshold, includesPastActivity: includesPastActivity
            )
        }
        return DeviceActivityEvent(
            applications: apps, categories: categories, webDomains: webDomains, threshold: threshold
        )
    }

    private func withDefaults(_ body: (UserDefaults) throws -> Void) throws {
        let suite = "flint.tests.recoverySafety.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        try body(defaults)
    }
}

final class FlintScheduleOccurrenceEqualityTests: XCTestCase {
    /// The upgrade-baseline test compares persisted records against freshly built ones. Only
    /// `protection.occurrence` is wall-clock-derived and must be normalized; every other field
    /// still has to match, or the helper would hide a real regression.
    func testIgnoringOccurrenceStripsOnlyTheWallClockWindow() throws {
        let base = FlintScheduleRule(id: "x", name: "Original", schedule: .init(startHour: 9, endHour: 17))
        var withWindow = base
        var protection = try XCTUnwrap(base.protection)
        protection.occurrence = .init(start: Date(timeIntervalSince1970: 100),
                                      end: Date(timeIntervalSince1970: 200))
        withWindow.protection = protection
        XCTAssertNotEqual(withWindow, base, "a live occurrence makes the raw records unequal")
        XCTAssertEqual(withWindow.ignoringOccurrence, base.ignoringOccurrence)

        var renamed = withWindow
        renamed.name = "Renamed"
        XCTAssertNotEqual(renamed.ignoringOccurrence, base.ignoringOccurrence, "other fields stay strict")
    }
}

private extension FlintScheduleRule {
    /// `protection.occurrence` is derived from the wall clock at load time, so a test that
    /// asserts persistence equality must not depend on whether "now" currently falls inside
    /// the rule's window. Everything else in the record is still compared strictly.
    var ignoringOccurrence: FlintScheduleRule {
        guard var protection else { return self }
        protection.occurrence = nil
        return FlintScheduleRule(id: id, name: name, schedule: schedule, breakLevel: breakLevel,
                                 selection: selection, allowListMode: allowListMode, enabled: enabled,
                                 protection: protection, oneShot: oneShot)
    }
}
