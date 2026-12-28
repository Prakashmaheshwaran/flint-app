import XCTest
@testable import FlintCore

/// The commit-point publisher: it writes the projection every time, but reloads widgets and
/// notifies observers only when the content changed.
final class FlintProtectionStatusHooksTests: XCTestCase {
    private var suiteName: String!
    private var defaults: UserDefaults!
    private var reloads = 0
    private var notifications = 0
    private var active: FlintActiveSession?

    override func setUp() {
        super.setUp()
        suiteName = "FlintProtectionStatusHooksTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        reloads = 0
        notifications = 0
        active = nil
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    private var effects: FlintProtectionStatus.PublicationEffects {
        .init(reloadTimelines: { [unowned self] _ in reloads += 1 },
              postDarwinNotification: { [unowned self] _ in notifications += 1 })
    }

    private var environment: FlintProtectionStatus.ObservationEnvironment {
        .init(authorized: { true }, registeredActivities: { [] }, clock: .system,
              loadActiveSession: { [unowned self] in active }, hasActiveSessionRecord: { [unowned self] in active != nil },
              loadArmingHealth: { .init() })
    }

    @discardableResult
    private func publish(at now: Date, writer: FlintProtectionStatus.Writer = .host) -> FlintProtectionStatusSnapshot {
        FlintProtectionStatus.publishAfterCommit(writer: writer, now: now, defaults: defaults,
                                                 ledger: { nil }, environment: environment, effects: effects)
    }

    func testUnchangedContentRefreshesTheBlobWithoutReloadingWidgets() throws {
        let now = Date(timeIntervalSince1970: 1_793_206_800)
        publish(at: now)
        XCTAssertEqual(reloads, 1)
        XCTAssertEqual(notifications, 1)
        publish(at: now.addingTimeInterval(30), writer: .monitor)
        XCTAssertEqual(reloads, 1, "same content: no widget reload")
        XCTAssertEqual(notifications, 1)
        let stored = try XCTUnwrap(FlintProtectionStatus.storedSnapshot(in: defaults))
        XCTAssertEqual(stored.observedAt, now.addingTimeInterval(30), "the blob itself is refreshed")
        XCTAssertEqual(stored.writer, "monitor")
        publish(at: now.addingTimeInterval(2 * 3600))
        XCTAssertEqual(reloads, 2, "a validity extension of an hour or more nudges readers")
    }

    func testChangedContentReloadsWidgetsAndNotifies() {
        let now = Date(timeIntervalSince1970: 1_793_206_800)
        publish(at: now)
        active = FlintActiveSession(name: "Focus", startedAt: now, endsAt: nil, breakLevel: .easy,
                                    monitorName: "flint.session.0000000000000000")
        publish(at: now.addingTimeInterval(5))
        XCTAssertEqual(reloads, 2)
        XCTAssertEqual(notifications, 2)
    }

    func testNoLedgerMeansNoClaimOfProtection() {
        let snapshot = publish(at: Date(timeIntervalSince1970: 1_793_206_800))
        XCTAssertEqual(snapshot.state, .unavailable, "an unknown pass (possible recovery) proves nothing")
        XCTAssertNil(FlintProtectionStatus.load(now: snapshot.observedAt, from: defaults))
    }

    func testTheHostIsTheWriterOutsideAnExtension() {
        XCTAssertEqual(FlintProtectionStatus.Writer.current, .host)
        typealias W = FlintProtectionStatus.Writer
        XCTAssertEqual(W.writer(forBundleID: "app.flint.focus.shield-action", isExtension: true), .shieldAction)
        XCTAssertEqual(W.writer(forBundleID: "app.flint.focus.monitor", isExtension: true), .monitor)
        XCTAssertEqual(W.writer(forBundleID: "app.flint.focus.widgets", isExtension: true), .host,
                       "read-only extensions aren't labelled as an enforcement writer")
    }

    func testThresholdsAreKnownOnlyForToday() {
        let now = Date(timeIntervalSince1970: 1_793_206_800)
        let a = FlintLimitRule(id: "limit-a", name: "A", thresholdMinutes: 30)
        let b = FlintLimitRule(id: "limit-b", name: "B", thresholdMinutes: 30)
        XCTAssertTrue(FlintDesiredRules.save([a, b], key: .limits, to: defaults))
        FlintLimitThresholds.markReached(a, at: now, in: defaults)
        FlintLimitThresholds.markReached(b, at: now.addingTimeInterval(-86_400 * 2), in: defaults)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        XCTAssertEqual(FlintLimitThresholds.reachedToday(now: now, calendar: calendar, in: defaults), ["limit-a": true])
        FlintLimitThresholds.clear("limit-a", in: defaults)
        XCTAssertEqual(FlintLimitThresholds.reachedToday(now: now, calendar: calendar, in: defaults), [:])
    }

    func testAMarkDoesNotOutliveADisableOrAThresholdChange() {
        let now = Date(timeIntervalSince1970: 1_793_206_800)
        var limit = FlintLimitRule(id: "limit-a", name: "A", thresholdMinutes: 30)
        XCTAssertTrue(FlintDesiredRules.save([limit], key: .limits, to: defaults))
        FlintLimitThresholds.markReached(limit, at: now, in: defaults)
        limit.enabled = false
        FlintLimitThresholds.prune(keeping: [limit], in: defaults)
        XCTAssertEqual(FlintLimitThresholds.reachedToday(now: now, in: defaults), [:], "disabled: its shield was cleared")
        limit.enabled = true
        FlintLimitThresholds.markReached(limit, at: now, in: defaults)
        limit.thresholdMinutes = 60
        FlintLimitThresholds.prune(keeping: [limit], in: defaults)
        XCTAssertEqual(FlintLimitThresholds.reachedToday(now: now, in: defaults), [:], "a new threshold hasn't fired")
    }

    func testAnOpenEndedSessionIsArmedOnlyWithItsTargets() {
        let now = Date(timeIntervalSince1970: 1_793_206_800)
        active = FlintActiveSession(name: "Focus", startedAt: now, endsAt: nil, breakLevel: .easy,
                                    monitorName: "flint.session.0000000000000000")
        let withoutTargets = FlintProtectionStatus.publishAfterCommit(
            writer: .host, now: now, defaults: defaults, ledger: { nil }, environment: environment,
            sessionTargets: { _ in false }, effects: effects)
        XCTAssertNil(withoutTargets.session, "no frozen targets: not shown as an armed session")
    }

    func testCommittedPassPublishesApplyingUntilReleaseAndResumeAcknowledgements() throws {
        // The mocked pass scope references a schedule; it must have readable desired state.
        XCTAssertTrue(FlintDesiredRules.save([FlintScheduleRule](), key: .schedules, to: defaults))
        XCTAssertTrue(FlintDesiredRules.save([FlintLimitRule](), key: .limits, to: defaults))
        XCTAssertTrue(FlintDesiredRules.save([FlintOpenLimitRule](), key: .openLimits, to: defaults))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("status-pass-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        var wall = Date(timeIntervalSince1970: 1_793_206_800)
        var monotonic: TimeInterval = 1000
        var marker: Date?
        var resumeFails = false
        enum Fault: Error { case injected }
        let clock = FlintClock(now: { wall }, monotonic: { monotonic }, bootSessionID: { "test-boot" }, calendar: { .current })
        let ledger = FlintProtectionLedger(directory: directory, clock: clock, initializedMarker: { marker },
            setInitializedMarker: { marker = $0 }, migrate: { $0.importLegacyPass(.absent, at: $1) })
        let scope = FlintPassScope(revision: "status-review", sessions: [], rules: [
            .init(id: "schedule:test", name: "Fixture rule", kind: .schedule,
                naturalStart: wall.addingTimeInterval(-60), naturalEnd: wall.addingTimeInterval(7200),
                storeName: "flint.test", activityName: "flint.rule.test")
        ], stores: ["flint.test"])
        let controller = FlintEmergencyPassController(environment: .init(ledger: { ledger }, clock: clock,
            scope: { _, _ in scope }, registerCarrier: { _, _, _ in }, terminate: { _, _ in }, release: { _ in },
            resume: { _, _ in if resumeFails { throw Fault.injected } }, emit: { _ in }, afterCommit: { throw Fault.injected }))
        let observation = FlintProtectionStatus.ObservationEnvironment(authorized: { true }, registeredActivities: { [] },
            clock: clock, loadActiveSession: { nil }, hasActiveSessionRecord: { false }, loadArmingHealth: { .init() },
            loadLedgerState: { try? ledger.peek().get() })
        func status() -> FlintProtectionStatusSnapshot {
            FlintProtectionStatus.publishAfterCommit(now: wall, defaults: defaults, ledger: { ledger },
                environment: observation, effects: .silent)
        }
        func display() -> FlintProtectionStatusSnapshot {
            // App detail and shield configuration omit the commit hook's recovery flag.
            FlintProtectionStatusBuilder.make(FlintProtectionStatus.currentInputs(now: wall, defaults: defaults,
                environment: observation))
        }
        let preview = try controller.preview().get()
        XCTAssertEqual(controller.use(previewRevision: preview.revision, operationID: "status-pass"), .failure(.applying))
        XCTAssertEqual(status().state, .degraded)
        XCTAssertTrue(status().degradedReasons.contains("recovery_applying"))
        XCTAssertEqual(display().state, .degraded)
        XCTAssertTrue(display().degradedReasons.contains("recovery_applying"), "pending release is derived internally")
        _ = try controller.reconcile().get()
        XCTAssertEqual(status().state, .suspended, "only after release acknowledgement")
        XCTAssertEqual(display().state, .suspended)
        wall.addTimeInterval(3600); monotonic += 3600
        resumeFails = true
        XCTAssertEqual(controller.reconcile(), .failure(.applying))
        XCTAssertEqual(status().state, .degraded)
        XCTAssertTrue(status().degradedReasons.contains("recovery_applying"))
        XCTAssertEqual(display().state, .degraded)
        XCTAssertTrue(display().degradedReasons.contains("recovery_applying"), "pending resume is derived internally")
        XCTAssertTrue(FlintProtectionStatus.currentInputs(now: wall, defaults: defaults,
            environment: observation, recoveryApplying: false).recoveryApplying, "a caller cannot suppress durable pending work")
        resumeFails = false
        _ = try controller.reconcile().get()
        XCTAssertFalse(status().degradedReasons.contains("recovery_applying"))
        XCTAssertFalse(display().degradedReasons.contains("recovery_applying"))
        XCTAssertEqual(try ledger.peek().get().operations.filter { $0.kind == "pass" }.count, 1)
    }

    private func makeProtectionFixture(
        directory: URL,
        wall: @escaping () -> Date,
        monotonic: @escaping () -> TimeInterval
    ) throws -> FlintProtectionLedger {
        XCTAssertTrue(FlintDesiredRules.save([FlintScheduleRule](), key: .schedules, to: defaults))
        XCTAssertTrue(FlintDesiredRules.save([FlintLimitRule](), key: .limits, to: defaults))
        XCTAssertTrue(FlintDesiredRules.save([FlintOpenLimitRule](), key: .openLimits, to: defaults))
        var marker: Date?
        let clock = FlintClock(now: wall, monotonic: monotonic, bootSessionID: { "test-boot" }, calendar: { .current })
        let ledger = FlintProtectionLedger(directory: directory, clock: clock, initializedMarker: { marker },
            setInitializedMarker: { marker = $0 }, migrate: { $0.importLegacyPass(.absent, at: $1) })
        _ = try ledger.read().get()
        return ledger
    }

    private func installAppliedSession(
        _ session: FlintActiveSession,
        in ledger: FlintProtectionLedger,
        wall: Date,
        monotonic: TimeInterval
    ) throws {
        let instant = FlintLedgerInstant(wall: wall, monotonic: monotonic, bootID: "test-boot")
        try ledger.transaction { state in
            var authority = try XCTUnwrap(state.sessionAuthority)
            try authority.install(session, selection: Data("calc".utf8), source: .manual,
                operationID: "op-\(session.id)", fingerprint: "fp-\(session.id)",
                expectedRevision: authority.revision, at: instant)
            try authority.markApplied(session)
            state.sessionAuthority = authority
        }.get()
    }

    private func terminateSession(
        _ session: FlintActiveSession,
        in ledger: FlintProtectionLedger,
        at endedAt: Date
    ) throws {
        try ledger.transaction { state in
            var authority = try XCTUnwrap(state.sessionAuthority)
            try authority.terminate(session, outcome: .stopped, route: "manual_stop", at: endedAt)
            state.sessionAuthority = authority
        }.get()
    }

    func testMonitorWithUnreadableAuthorizationPreservesValidProtectedHostSnapshotDuringActiveSession() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("status-monitor-preserve-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        var wall = Date(timeIntervalSince1970: 1_793_206_830) // 03:30:30
        var monotonic: TimeInterval = 1000
        let ledger = try makeProtectionFixture(directory: directory, wall: { wall }, monotonic: { monotonic })

        let session = FlintActiveSession(id: "calc-easy", name: "Focus", startedAt: wall,
            endsAt: wall.addingTimeInterval(900), breakLevel: .easy, monitorName: "flint.session.calc",
            monotonicStart: monotonic, bootSessionID: "test-boot", contractVersion: 1, plannedDuration: 900)
        try installAppliedSession(session, in: ledger, wall: wall, monotonic: monotonic)
        active = session
        var registered: Set<String> = [session.monitorName]

        func env(authorized: Bool?) -> FlintProtectionStatus.ObservationEnvironment {
            .init(authorized: { authorized }, registeredActivities: { registered },
                  clock: FlintClock(now: { wall }, monotonic: { monotonic }, bootSessionID: { "test-boot" }, calendar: { .current }),
                  loadActiveSession: { [unowned self] in self.active },
                  hasActiveSessionRecord: { [unowned self] in self.active != nil },
                  loadArmingHealth: { .init() },
                  loadLedgerState: { try? ledger.peek().get() })
        }

        // 1. Host starts session with .approved -> writes protected [] (writer: host).
        let hostStart = FlintProtectionStatus.publishAfterCommit(
            writer: .host, now: wall, defaults: defaults, ledger: { ledger },
            environment: env(authorized: true), effects: effects)
        XCTAssertEqual(hostStart.state, .protected)
        XCTAssertEqual(hostStart.degradedReasons, [])
        XCTAssertEqual(hostStart.writer, "host")
        XCTAssertEqual(reloads, 1)

        // 2. At 03:31:00, monitor intervalDidStart runs with unhydrated .notDetermined (authorized == nil).
        wall = wall.addingTimeInterval(30)
        monotonic += 30
        let monitorCallback = FlintProtectionStatus.publishAfterCommit(
            writer: .monitor, now: wall, defaults: defaults, ledger: { ledger },
            environment: env(authorized: nil), effects: effects)
        XCTAssertEqual(monitorCallback, hostStart, "unchanged monitor callback with unreadable auth preserves valid host snapshot")
        XCTAssertEqual(FlintProtectionStatus.load(now: wall, from: defaults), hostStart)
        XCTAssertEqual(reloads, 1, "no spurious widget reload")
        XCTAssertEqual(notifications, 1)

        // 3. Host ends session early -> transitions cleanly to not_protected [].
        wall = wall.addingTimeInterval(20)
        monotonic += 20
        try terminateSession(session, in: ledger, at: wall)
        active = nil
        registered = []
        let hostEnd = FlintProtectionStatus.publishAfterCommit(
            writer: .host, now: wall, defaults: defaults, ledger: { ledger },
            environment: env(authorized: true), effects: effects)
        XCTAssertEqual(hostEnd.state, .notProtected)
        XCTAssertEqual(hostEnd.degradedReasons, [])
        XCTAssertEqual(hostEnd.writer, "host")
        XCTAssertEqual(reloads, 2)
    }

    func testMonitorWithExplicitDeniedStillPublishesNotAuthorizedImmediately() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("status-monitor-denied-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        var wall = Date(timeIntervalSince1970: 1_793_206_830)
        var monotonic: TimeInterval = 1000
        let ledger = try makeProtectionFixture(directory: directory, wall: { wall }, monotonic: { monotonic })

        let session = FlintActiveSession(id: "calc-easy", name: "Focus", startedAt: wall,
            endsAt: wall.addingTimeInterval(900), breakLevel: .easy, monitorName: "flint.session.calc",
            monotonicStart: monotonic, bootSessionID: "test-boot", contractVersion: 1, plannedDuration: 900)
        try installAppliedSession(session, in: ledger, wall: wall, monotonic: monotonic)
        active = session

        func env(authorized: Bool?) -> FlintProtectionStatus.ObservationEnvironment {
            .init(authorized: { authorized }, registeredActivities: { [session.monitorName] },
                  clock: FlintClock(now: { wall }, monotonic: { monotonic }, bootSessionID: { "test-boot" }, calendar: { .current }),
                  loadActiveSession: { [unowned self] in self.active },
                  hasActiveSessionRecord: { [unowned self] in self.active != nil },
                  loadArmingHealth: { .init() },
                  loadLedgerState: { try? ledger.peek().get() })
        }

        _ = FlintProtectionStatus.publishAfterCommit(
            writer: .host, now: wall, defaults: defaults, ledger: { ledger },
            environment: env(authorized: true), effects: effects)

        // Revocation seen as .denied (authorized == false) in monitor must degrade immediately.
        wall = wall.addingTimeInterval(30)
        monotonic += 30
        let revoked = FlintProtectionStatus.publishAfterCommit(
            writer: .monitor, now: wall, defaults: defaults, ledger: { ledger },
            environment: env(authorized: false), effects: effects)
        XCTAssertEqual(revoked.state, .degraded)
        XCTAssertEqual(revoked.degradedReasons, ["not_authorized"])
        XCTAssertEqual(revoked.writer, "monitor")
        XCTAssertEqual(FlintProtectionStatus.load(now: wall, from: defaults)?.degradedReasons, ["not_authorized"])
        XCTAssertEqual(reloads, 2)
    }

    func testHostRevocationIsPreservedByMonitorWithUnreadableAuthorization() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("status-host-revoked-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        var wall = Date(timeIntervalSince1970: 1_793_206_830)
        var monotonic: TimeInterval = 1000
        let ledger = try makeProtectionFixture(directory: directory, wall: { wall }, monotonic: { monotonic })

        let session = FlintActiveSession(id: "calc-easy", name: "Focus", startedAt: wall,
            endsAt: wall.addingTimeInterval(900), breakLevel: .easy, monitorName: "flint.session.calc",
            monotonicStart: monotonic, bootSessionID: "test-boot", contractVersion: 1, plannedDuration: 900)
        try installAppliedSession(session, in: ledger, wall: wall, monotonic: monotonic)
        active = session

        func env(authorized: Bool?) -> FlintProtectionStatus.ObservationEnvironment {
            .init(authorized: { authorized }, registeredActivities: { [session.monitorName] },
                  clock: FlintClock(now: { wall }, monotonic: { monotonic }, bootSessionID: { "test-boot" }, calendar: { .current }),
                  loadActiveSession: { [unowned self] in self.active },
                  hasActiveSessionRecord: { [unowned self] in self.active != nil },
                  loadArmingHealth: { .init() },
                  loadLedgerState: { try? ledger.peek().get() })
        }

        let hostRevoked = FlintProtectionStatus.publishAfterCommit(
            writer: .host, now: wall, defaults: defaults, ledger: { ledger },
            environment: env(authorized: false), effects: effects)
        XCTAssertEqual(hostRevoked.state, .degraded)
        XCTAssertEqual(hostRevoked.degradedReasons, ["not_authorized"])

        wall = wall.addingTimeInterval(30)
        monotonic += 30
        let monitorAfter = FlintProtectionStatus.publishAfterCommit(
            writer: .monitor, now: wall, defaults: defaults, ledger: { ledger },
            environment: env(authorized: nil), effects: effects)
        XCTAssertEqual(monitorAfter, hostRevoked, "monitor must preserve host not_authorized degradation")
        XCTAssertEqual(FlintProtectionStatus.load(now: wall, from: defaults)?.degradedReasons, ["not_authorized"])
    }

    func testMonitorWithUnreadableAuthorizationDoesNotPreserveStaleHostSnapshotOnStateChangeOrDegradation() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("status-monitor-change-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        var wall = Date(timeIntervalSince1970: 1_793_206_830)
        var monotonic: TimeInterval = 1000
        let ledger = try makeProtectionFixture(directory: directory, wall: { wall }, monotonic: { monotonic })

        let session = FlintActiveSession(id: "calc-easy", name: "Focus", startedAt: wall,
            endsAt: wall.addingTimeInterval(900), breakLevel: .easy, monitorName: "flint.session.calc",
            monotonicStart: monotonic, bootSessionID: "test-boot", contractVersion: 1, plannedDuration: 900)
        var registered: Set<String> = []

        func env(authorized: Bool?) -> FlintProtectionStatus.ObservationEnvironment {
            .init(authorized: { authorized }, registeredActivities: { registered },
                  clock: FlintClock(now: { wall }, monotonic: { monotonic }, bootSessionID: { "test-boot" }, calendar: { .current }),
                  loadActiveSession: { [unowned self] in self.active },
                  hasActiveSessionRecord: { [unowned self] in self.active != nil },
                  loadArmingHealth: { .init() },
                  loadLedgerState: { try? ledger.peek().get() })
        }

        // Case 1: Host published not_protected, then a new session appears when monitor cannot read auth.
        // Monitor must not fabricate protected or retain stale not_protected.
        let hostIdle = FlintProtectionStatus.publishAfterCommit(
            writer: .host, now: wall, defaults: defaults, ledger: { ledger },
            environment: env(authorized: true), effects: effects)
        XCTAssertEqual(hostIdle.state, .notProtected)

        try installAppliedSession(session, in: ledger, wall: wall, monotonic: monotonic)
        active = session
        registered = [session.monitorName]
        wall = wall.addingTimeInterval(15)
        monotonic += 15
        let monitorNewSession = FlintProtectionStatus.publishAfterCommit(
            writer: .monitor, now: wall, defaults: defaults, ledger: { ledger },
            environment: env(authorized: nil), effects: effects)
        XCTAssertEqual(monitorNewSession.state, .unavailable)
        XCTAssertEqual(monitorNewSession.degradedReasons, ["state_unavailable"])

        // Case 2: Host publishes protected, then registration drops while monitor has unreadable auth.
        // Monitor must not hide registration_failed behind the old host snapshot.
        let hostStart = FlintProtectionStatus.publishAfterCommit(
            writer: .host, now: wall, defaults: defaults, ledger: { ledger },
            environment: env(authorized: true), effects: effects)
        XCTAssertEqual(hostStart.state, .protected)

        wall = wall.addingTimeInterval(30)
        monotonic += 30
        registered = []
        let regLost = FlintProtectionStatus.publishAfterCommit(
            writer: .monitor, now: wall, defaults: defaults, ledger: { ledger },
            environment: env(authorized: nil), effects: effects)
        XCTAssertEqual(regLost.state, .unavailable)
        XCTAssertTrue(regLost.degradedReasons.contains("registration_failed"))
        XCTAssertTrue(regLost.degradedReasons.contains("state_unavailable"))
        XCTAssertFalse(regLost.degradedReasons.contains("not_authorized"))

        // Case 3: Host publishes protected, then session expires/ends while monitor has unreadable auth.
        registered = [session.monitorName]
        _ = FlintProtectionStatus.publishAfterCommit(
            writer: .host, now: wall, defaults: defaults, ledger: { ledger },
            environment: env(authorized: true), effects: effects)
        wall = wall.addingTimeInterval(855)
        monotonic += 855
        try terminateSession(session, in: ledger, at: wall)
        active = nil
        registered = []
        let ended = FlintProtectionStatus.publishAfterCommit(
            writer: .monitor, now: wall, defaults: defaults, ledger: { ledger },
            environment: env(authorized: nil), effects: effects)
        XCTAssertEqual(ended.state, .unavailable, "expired/ended session must not keep stale protected snapshot")
        XCTAssertEqual(ended.degradedReasons, ["state_unavailable"])
        XCTAssertNil(FlintProtectionStatus.load(now: wall, from: defaults))
    }

    func testMonitorWithUnreadableAuthorizationPreservesHostSnapshotAcrossCooldownSubsecondJitter() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("status-monitor-jitter-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        var wall = Date(timeIntervalSince1970: 1_793_206_830)
        var monotonic: TimeInterval = 1000
        let ledger = try makeProtectionFixture(directory: directory, wall: { wall }, monotonic: { monotonic })

        try ledger.transaction { state in
            let instant = FlintLedgerInstant(wall: wall, monotonic: monotonic, bootID: "test-boot")
            state.pass.usage = .used
            state.pass.cooldownRemaining = 5 * 86_400
            state.pass.checkpoint = instant
        }.get()

        let session = FlintActiveSession(id: "calc-easy", name: "Focus", startedAt: wall,
            endsAt: wall.addingTimeInterval(900), breakLevel: .easy, monitorName: "flint.session.calc",
            monotonicStart: monotonic, bootSessionID: "test-boot", contractVersion: 1, plannedDuration: 900)
        try installAppliedSession(session, in: ledger, wall: wall, monotonic: monotonic)
        active = session

        func env(authorized: Bool?) -> FlintProtectionStatus.ObservationEnvironment {
            .init(authorized: { authorized }, registeredActivities: { [session.monitorName] },
                  clock: FlintClock(now: { wall }, monotonic: { monotonic }, bootSessionID: { "test-boot" }, calendar: { .current }),
                  loadActiveSession: { [unowned self] in self.active },
                  hasActiveSessionRecord: { [unowned self] in self.active != nil },
                  loadArmingHealth: { .init() },
                  loadLedgerState: { try? ledger.peek().get() })
        }

        let hostStart = FlintProtectionStatus.publishAfterCommit(
            writer: .host, now: wall, defaults: defaults, ledger: { ledger },
            environment: env(authorized: true), effects: effects)
        XCTAssertEqual(hostStart.state, .protected)
        XCTAssertEqual(hostStart.pass.eligibility, .coolingDown)

        wall = wall.addingTimeInterval(30.005)
        monotonic += 30.000
        let monitorCallback = FlintProtectionStatus.publishAfterCommit(
            writer: .monitor, now: wall, defaults: defaults, ledger: { ledger },
            environment: env(authorized: nil), effects: effects)
        XCTAssertEqual(monitorCallback, hostStart)
        XCTAssertEqual(reloads, 1)
    }
}
