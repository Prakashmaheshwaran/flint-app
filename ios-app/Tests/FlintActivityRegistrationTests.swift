import XCTest
import DeviceActivity
import ManagedSettings
@testable import FlintCore

final class FakeActivityCenter: FlintActivityRegistering {
    var held: [DeviceActivityName: FlintActivityRegistration] = [:]
    var starts: [String] = []
    var stops: [[String]] = []
    var refused: Set<String> = []
    var hideAccepted = false
    var hiddenSchedules: Set<String> = []
    var onStart: ((String) -> Void)?
    var onStartEvents: ((String, [DeviceActivityEvent.Name: DeviceActivityEvent]) -> [DeviceActivityEvent.Name: DeviceActivityEvent])?
    var activities: [DeviceActivityName] { Array(held.keys) }
    func schedule(for name: DeviceActivityName) -> DeviceActivitySchedule? {
        hiddenSchedules.contains(name.rawValue) ? nil : held[name]?.schedule
    }
    func events(for name: DeviceActivityName) -> [DeviceActivityEvent.Name: DeviceActivityEvent] {
        held[name]?.events ?? [:]
    }
    func startMonitoring(_ name: DeviceActivityName, during schedule: DeviceActivitySchedule,
                         events: [DeviceActivityEvent.Name: DeviceActivityEvent]) throws {
        starts.append(name.rawValue)
        onStart?(name.rawValue)
        if refused.contains(name.rawValue) { throw DeviceActivityCenter.MonitoringError.excessiveActivities }
        if !hideAccepted {
            let storedEvents = onStartEvents?(name.rawValue, events) ?? events
            held[name] = .init(name: name.rawValue, schedule: schedule, events: storedEvents)
        }
    }
    func stopMonitoring(_ names: [DeviceActivityName]) {
        stops.append(names.map(\.rawValue).sorted())
        for name in names { held.removeValue(forKey: name) }
    }
}

final class FlintActivityRegistrationTests: XCTestCase {
    func testUnchangedRegistrationIsObservedWithoutRestarting() {
        let center = FakeActivityCenter()
        let request = activity("flint.rule.same")
        center.held[.init(request.name)] = request
        let report = reconcile([request], center)
        XCTAssertTrue(center.starts.isEmpty)
        XCTAssertTrue(center.stops.isEmpty)
        XCTAssertEqual(report.attempted, 0)
        XCTAssertEqual(report.armed, 1)
        XCTAssertEqual(report.observedActivities, [request.name])
    }

    func testOnlyMissingChangedAndRemovedActivitiesAreTouched() {
        let center = FakeActivityCenter()
        let unchanged = activity("flint.rule.unchanged")
        let changed = activity("flint.rule.changed", hour: 10)
        let removed = activity("flint.rule.removed")
        let session = activity("flint.session")
        for request in [unchanged, activity(changed.name), removed, session] {
            center.held[.init(request.name)] = request
        }
        var cleared: [String] = []
        let report = FlintActivityRegistration.reconcile(
            [unchanged, changed, activity("flint.rule.new")], prefix: "flint.rule.", enabled: 3,
            validationFailures: [], center: center, defaults: nil, onRemove: { cleared.append($0) })
        XCTAssertEqual(center.starts, [changed.name, "flint.rule.new"])
        XCTAssertEqual(center.stops, [[removed.name]])
        XCTAssertEqual(cleared, [removed.name])
        XCTAssertNotNil(center.held[.init(session.name)])
        XCTAssertEqual(report.observed, 3)
    }

    func testEventThresholdChangesAndScheduleDefinitionChangesRestart() {
        let center = FakeActivityCenter()
        var request = activity("flint.rule.event")
        request.events = [.init("budget"): .init(threshold: .init(minute: 30))]
        center.held[.init(request.name)] = request
        request.events = [.init("budget"): .init(threshold: .init(minute: 45))]
        XCTAssertEqual(reconcile([request], center).attempted, 1)
        request.configurationChanged = true
        XCTAssertEqual(reconcile([request], center).attempted, 1)
    }

    func testRefusalIsRecordedAndOtherActivitiesStillRegister() {
        let center = FakeActivityCenter()
        center.refused = ["flint.rule.refused"]
        let report = reconcile([activity("flint.rule.refused"), activity("flint.rule.ok")], center)
        XCTAssertEqual(report.attempted, 2)
        XCTAssertEqual(report.armed, 1)
        XCTAssertEqual(report.observedActivities, ["flint.rule.ok"])
        XCTAssertEqual(report.failures.map(\.activityName), ["flint.rule.refused"])
    }

    func testAcceptedButUnobservedRegistrationIsNotHealthy() {
        let center = FakeActivityCenter()
        center.hideAccepted = true
        let report = reconcile([activity("flint.rule.hidden")], center)
        XCTAssertEqual(report.armed, 1, "accepted call and observed state are different facts")
        XCTAssertEqual(report.observed, 0)
        XCTAssertEqual(report.failures.count, 1)
    }

    func testEmptyDomainStopsOnlyItsOwnStaleActivitiesAndNeverPassesEmptyStop() {
        let center = FakeActivityCenter()
        let session = activity("flint.session")
        center.held[.init(session.name)] = session
        XCTAssertEqual(reconcile([], center).observed, 0)
        XCTAssertTrue(center.stops.isEmpty)
        let stale = activity("flint.rule.stale")
        center.held[.init(stale.name)] = stale
        _ = reconcile([], center)
        XCTAssertEqual(center.stops, [[stale.name]])
        XCTAssertEqual(center.activities, [.init(session.name)])
    }

    func testChangedDefinitionRefusalDoesNotBecomeTheAcceptedBaseline() {
        let center = FakeActivityCenter()
        var request = activity("flint.rule.changed")
        center.held[.init(request.name)] = request
        request.configurationChanged = true
        center.refused.insert(request.name)
        var cleared: [String] = []
        let report = FlintActivityRegistration.reconcile([request], prefix: "flint.rule.", enabled: 1,
            validationFailures: [], center: center, defaults: nil, onRemove: {
                cleared.append($0)
            })
        XCTAssertEqual(report.observed, 0)
        XCTAssertEqual(report.failures.count, 1)
        XCTAssertTrue(cleared.isEmpty, "a refusal must preserve the last-good shield")
        XCTAssertTrue(center.stops.isEmpty)
        XCTAssertEqual(center.activities, [.init(request.name)], "retain the last-good finite end")
    }

    func testAcceptedLimitStartWithMissingOrContradictoryLiveEventIsNotObservedAndPreservesBaseline() throws {
        let appA: ApplicationToken = try fictionalRuleToken("limit-app-a")
        let appB: ApplicationToken = try fictionalRuleToken("limit-app-b")
        let catA: ActivityCategoryToken = try fictionalRuleToken("limit-cat-a")
        let catB: ActivityCategoryToken = try fictionalRuleToken("limit-cat-b")
        let webA: WebDomainToken = try fictionalRuleToken("limit-web-a")
        let webB: WebDomainToken = try fictionalRuleToken("limit-web-b")
        let eventName = DeviceActivityEvent.Name("flint.limitEvent.budget")
        let expectedEvent = limitEvent(apps: [appA], categories: [catA], webDomains: [webA],
                                       threshold: .init(minute: 60), includesPastActivity: true)

        var badLiveCases: [(String, [DeviceActivityEvent.Name: DeviceActivityEvent])] = [
            ("absent", [:]),
            ("substituted-name", [.init("flint.limitEvent.other"): expectedEvent]),
            ("extra-event", [eventName: expectedEvent, .init("flint.limitEvent.extra"): expectedEvent]),
            ("wrong-budget", [eventName: limitEvent(apps: [appA], categories: [catA], webDomains: [webA],
                                                    threshold: .init(minute: 30), includesPastActivity: true)]),
            ("zero-budget", [eventName: limitEvent(apps: [appA], categories: [catA], webDomains: [webA],
                                                   threshold: .init(minute: 0), includesPastActivity: true)]),
            ("invalid-calendar-unit", [eventName: limitEvent(apps: [appA], categories: [catA], webDomains: [webA],
                                                             threshold: .init(year: 1, minute: 60), includesPastActivity: true)]),
            ("wrong-app", [eventName: limitEvent(apps: [appB], categories: [catA], webDomains: [webA],
                                                 threshold: .init(minute: 60), includesPastActivity: true)]),
            ("wrong-category", [eventName: limitEvent(apps: [appA], categories: [catB], webDomains: [webA],
                                                      threshold: .init(minute: 60), includesPastActivity: true)]),
            ("wrong-web", [eventName: limitEvent(apps: [appA], categories: [catA], webDomains: [webB],
                                                 threshold: .init(minute: 60), includesPastActivity: true)]),
        ]
        if #available(iOS 17.4, *) {
            badLiveCases.append(("includesPastActivity-false", [
                eventName: DeviceActivityEvent(applications: [appA], categories: [catA], webDomains: [webA],
                                               threshold: .init(minute: 60), includesPastActivity: false),
            ]))
        }

        for (label, liveEvents) in badLiveCases {
            let suite = "flint.tests.regEvent.\(UUID().uuidString)"
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }

            let center = FakeActivityCenter()
            center.onStartEvents = { _, _ in liveEvents }
            var request = allDayLimit("flint.limit.strict")
            request.events = [eventName: expectedEvent]

            let report = FlintActivityRegistration.reconcile(
                [request], prefix: "flint.limit.", enabled: 1, validationFailures: [],
                center: center, defaults: defaults
            )
            XCTAssertEqual(report.attempted, 1, label)
            XCTAssertEqual(report.armed, 1, label)
            XCTAssertEqual(report.observed, 0, label)
            XCTAssertEqual(report.failures.count, 1, label)
            XCTAssertTrue(report.failures.first?.reason.contains("usage event") == true, label)
            XCTAssertNil(FlintActivityDefinition.load(from: defaults)[request.name],
                         "unverified live event must not become a persisted baseline (\(label))")
        }
    }

    func testStaleSameNameHideAcceptedEventDoesNotReportObservedOrPoisonBaseline() throws {
        let suite = "flint.tests.staleSameName.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let appA: ApplicationToken = try fictionalRuleToken("stale-app-a")
        let eventName = DeviceActivityEvent.Name("flint.limitEvent.same")
        let oldRequest = allDayLimit("flint.limit.same", events: [
            eventName: limitEvent(apps: [appA], threshold: .init(minute: 30), includesPastActivity: true),
        ])
        let newRequest = allDayLimit("flint.limit.same", events: [
            eventName: limitEvent(apps: [appA], threshold: .init(minute: 60), includesPastActivity: true),
        ], retainedUntil: Date(timeIntervalSinceReferenceDate: 90_000))

        let center = FakeActivityCenter()
        center.held[.init(oldRequest.name)] = oldRequest
        // Persist the last-good 30m baseline first.
        let initial = FlintActivityRegistration.reconcile(
            [oldRequest], prefix: "flint.limit.", enabled: 1, validationFailures: [],
            center: center, defaults: defaults
        )
        XCTAssertEqual(initial.observed, 1)
        XCTAssertTrue(center.starts.isEmpty)

        // Now startMonitoring accepts without throwing, but leaves the stale 30m same-name entry in place.
        center.hideAccepted = true
        var cleared: [String] = []
        let updated = FlintActivityRegistration.reconcile(
            [newRequest], prefix: "flint.limit.", enabled: 1, validationFailures: [],
            center: center, defaults: defaults, now: Date(timeIntervalSinceReferenceDate: 80_000),
            onRemove: { cleared.append($0) }
        )
        XCTAssertEqual(updated.attempted, 1, "one bounded repair attempt")
        XCTAssertEqual(updated.armed, 1, "accepted call and observed state remain separate facts")
        XCTAssertEqual(updated.observed, 0, "stale same-name live event must never verify as observed")
        XCTAssertEqual(updated.failures.count, 1)
        XCTAssertTrue(updated.failures.first?.reason.contains("usage event") == true)
        XCTAssertEqual(FlintActivityDefinition.load(from: defaults)[oldRequest.name], oldRequest.definition,
                       "unobserved 60m attempt must not overwrite the last-good 30m baseline")
        XCTAssertTrue(center.stops.isEmpty, "stale finite predecessor must not be stopped")
        XCTAssertTrue(cleared.isEmpty, "stale finite predecessor shield must not be cleared early")
    }

    private func activity(_ name: String, hour: Int = 9) -> FlintActivityRegistration {
        .init(name: name, schedule: .init(intervalStart: .init(hour: hour), intervalEnd: .init(hour: 17), repeats: true))
    }

    private func allDayLimit(
        _ name: String,
        events: [DeviceActivityEvent.Name: DeviceActivityEvent] = [:],
        retainedUntil: Date? = nil
    ) -> FlintActivityRegistration {
        .init(
            name: name,
            schedule: .init(intervalStart: .init(hour: 0, minute: 0), intervalEnd: .init(hour: 23, minute: 59, second: 59), repeats: true),
            events: events,
            retainedUntil: retainedUntil
        )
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

    private func reconcile(_ requests: [FlintActivityRegistration], _ center: FakeActivityCenter)
        -> FlintArmingHealth.DomainReport {
        FlintActivityRegistration.reconcile(requests, prefix: "flint.rule.", enabled: requests.count,
                                             validationFailures: [], center: center, defaults: nil)
    }
}
