import XCTest
import CryptoKit
import FamilyControls
import DeviceActivity
import ManagedSettings
@testable import FlintCore

/// Host unit tests covering Voluntary Edit Delay acceptance matrix `ED-U01..ED-U17`.
/// Uses fake adapters and synthetic clocks; proves Core invariants, monotonic timers,
/// lock/recovery boundaries, and delete safety without claiming OS Screen Time delivery.
final class FlintEditDelayTests: XCTestCase {

    // MARK: - Helpers

    private func makeEditDelayStore(_ h: RuleHarness, writable: @escaping () -> Bool = { true }) -> FlintEditDelayStore {
        FlintEditDelayStore(
            defaults: { h.defaults },
            ledger: { h.ledgerAvailable ? h.ledger : nil },
            clock: h.clock,
            storageWritable: writable
        )
    }

    private func armEditDelay(_ duration: FlintEditDelayDuration, in h: RuleHarness) {
        let store = makeEditDelayStore(h)
        let outcome = store.requestChange(to: duration, confirmed: true, origin: .interactive)
        guard case let .applied(config) = outcome else {
            XCTFail("Expected Edit Delay \(duration) to arm immediately, got \(outcome)")
            return
        }
        XCTAssertEqual(config.duration, duration)
    }

    private func makeCooldownHarness(_ h: RuleHarness) -> (
        controller: FlintUsageCooldownController,
        monitorSpecs: () -> [String: FlintUsageCooldownRegistration.MonitorSpec],
        shields: () -> [String: Data]
    ) {
        var specs: [String: FlintUsageCooldownRegistration.MonitorSpec] = [:]
        var shields: [String: Data] = [:]
        let env = FlintUsageEngineEnvironment(
            ledger: { h.ledgerAvailable ? h.ledger : nil },
            clock: h.clock,
            rulesEnvironment: h.environment,
            wait: { h.advance($0) },
            isAuthorizedForSetup: { true },
            isAuthorizedForEnforcement: { true },
            registeredActivities: { Set(specs.keys) },
            hasMonitorEvent: { activity, event in specs[activity]?.eventMinutes[event] != nil },
            ensureMonitor: { spec, _ in specs[spec.name] = spec; return true },
            stopMonitors: { names in for n in names { specs.removeValue(forKey: n) } },
            applyShield: { storeName, data in
                if let data { shields[storeName] = data } else { shields.removeValue(forKey: storeName) }
                return true
            },
            publishStatus: {},
            recordHealth: { _, _ in }
        )
        return (FlintUsageCooldownController(environment: env), { specs }, { shields })
    }

    private func makeSelection(_ names: String...) throws -> FamilyActivitySelection {
        var selection = FamilyActivitySelection()
        var tokens = Set<ApplicationToken>()
        for name in names {
            tokens.insert(try fictionalRuleToken(name))
        }
        selection.applicationTokens = tokens
        return selection
    }

    /// Installs multiple rules of the same type without overwriting earlier ones.
    @discardableResult
    private func installMany<Rule: FlintGatedRule>(_ initial: [Rule], in h: RuleHarness) -> [Rule] {
        XCTAssertTrue(FlintRuleStoreLock.prepareInitialization(environment: h.environment))
        let prepared: [Rule] = initial.map { item in
            var rule = item
            let occ = rule.templateOccurrence(at: h.now)
            rule.protection?.occurrence = occ
            FlintRuleOccurrenceClock.observe(&rule, clock: h.clock)
            if rule.enabled { h.center.held[.init(rule.activityName)] = rule.registration() }
            return rule
        }
        XCTAssertTrue(FlintDesiredRules.save(prepared, key: Rule.domain, to: h.defaults))
        return prepared
    }

    /// Creates an inactive schedule (21:00-22:00 UTC) when harness `now` is 12:00 UTC.
    private func inactiveSchedule(id: String = "bedtime", name: String = "Bedtime",
                                  startHour: Int = 21, endHour: Int = 22,
                                  tier: BreakLevel = .hardcore, enabled: Bool = true) -> FlintScheduleRule {
        FlintScheduleRule(
            id: id,
            name: name,
            schedule: .init(startHour: startHour, endHour: endHour),
            breakLevel: tier,
            allowListMode: false,
            enabled: enabled,
            protection: .init(timeZoneID: "UTC")
        )
    }

    // MARK: - ED-U01: Honest Scope & Arming

    func testEDU01_1HourDelayAppliesToInactiveRulesAndEnabledLimitsStayActive() throws {
        let h = try RuleHarness(); defer { h.clean() }
        // 12:00 UTC; Bedtime is 21:00-22:00 (inactive).
        let schedule = h.install(inactiveSchedule(tier: .easy))
        let limits = installMany([
            FlintLimitRule(
                id: "disabled-time", name: "Disabled Time", thresholdMinutes: 30,
                breakLevel: .hardcore, enabled: false, protection: .init(timeZoneID: "UTC")
            ),
            FlintLimitRule(
                id: "enabled-time", name: "Enabled Time", thresholdMinutes: 30,
                breakLevel: .hardcore, enabled: true, protection: .init(timeZoneID: "UTC")
            )
        ], in: h)
        let disabledTimeLimit = limits[0]
        let enabledTimeLimit = limits[1]
        let openLimits = installMany([
            FlintOpenLimitRule(
                id: "disabled-open", name: "Disabled Open", opensAllowed: 3,
                breakLevel: .hardcore, enabled: false, protection: .init(timeZoneID: "UTC")
            ),
            FlintOpenLimitRule(
                id: "enabled-open", name: "Enabled Open", opensAllowed: 3,
                breakLevel: .hardcore, enabled: true, protection: .init(timeZoneID: "UTC")
            )
        ], in: h)
        let disabledOpenLimit = openLimits[0]
        let enabledOpenLimit = openLimits[1]

        armEditDelay(.hour1, in: h)
        let arbiter = FlintRuleArbiter(environment: h.environment)

        // 1. Inactive Schedule turn-off requires 1-hour Edit Delay.
        let schedResult = arbiter.setEnabled(FlintScheduleRule.self, id: schedule.id, enabled: false,
                                             revision: schedule.revision, confirmation: nil, origin: .interactive)
        guard case let .editDelayRequired(schedTicket, schedDuration, schedAction) = schedResult else {
            return XCTFail("Expected .editDelayRequired for inactive schedule, got \(schedResult)")
        }
        XCTAssertEqual(schedDuration, 3_600)
        XCTAssertEqual(schedAction, .turnOff)
        guard case .queued = arbiter.setEnabled(FlintScheduleRule.self, id: schedule.id, enabled: false,
                                                revision: schedule.revision, confirmation: schedTicket, origin: .interactive) else {
            return XCTFail("Expected .queued after confirming Edit Delay")
        }

        // 2. Disabled Daily Time Limit weakening & Disabled Open Limit weakening/delete require 1-hour Edit Delay.
        var weakerDisabledTime = disabledTimeLimit; weakerDisabledTime.thresholdMinutes = 60
        let dtResult = arbiter.upsert(weakerDisabledTime, confirmation: nil, origin: .interactive)
        guard case let .editDelayRequired(_, dtDuration, .edit) = dtResult else {
            return XCTFail("Expected .editDelayRequired for disabled daily limit edit, got \(dtResult)")
        }
        XCTAssertEqual(dtDuration, 3_600)

        var weakerDisabledOpen = disabledOpenLimit; weakerDisabledOpen.opensAllowed = 10
        let doEditResult = arbiter.upsert(weakerDisabledOpen, confirmation: nil, origin: .interactive)
        guard case let .editDelayRequired(_, doEditDuration, .edit) = doEditResult else {
            return XCTFail("Expected .editDelayRequired for disabled open limit edit, got \(doEditResult)")
        }
        XCTAssertEqual(doEditDuration, 3_600)

        // Disabled Open Limit delete (in a clean harness with no active daily limits blocking FlintRuleDeletionGuard)
        // also requires 1-hour Edit Delay.
        let hClean = try RuleHarness(); defer { hClean.clean() }
        let soloDisabledOpen = hClean.install(FlintOpenLimitRule(
            id: "solo-open", name: "Solo Open", opensAllowed: 3,
            breakLevel: .hardcore, enabled: false, protection: .init(timeZoneID: "UTC")
        ))
        armEditDelay(.hour1, in: hClean)
        let doResult = FlintRuleArbiter(environment: hClean.environment).delete(
            FlintOpenLimitRule.self, id: soloDisabledOpen.id,
            revision: soloDisabledOpen.revision, confirmation: nil, origin: .interactive
        )
        guard case let .editDelayRequired(_, doDuration, .delete) = doResult else {
            return XCTFail("Expected .editDelayRequired for disabled open limit delete, got \(doResult)")
        }
        XCTAssertEqual(doDuration, 3_600)

        // 3. Enabled Daily Time Limit & Open Limit stay governed by active FlintProtectionPolicy (NOT Edit Delay).
        var weakerEnabledTime = enabledTimeLimit; weakerEnabledTime.thresholdMinutes = 60
        let etResult = arbiter.upsert(weakerEnabledTime, confirmation: nil, origin: .interactive)
        guard case .deferRequired = etResult else {
            return XCTFail("Expected active Hardcore Daily Limit to return .deferRequired, got \(etResult)")
        }
        let eoResult = arbiter.setEnabled(FlintOpenLimitRule.self, id: enabledOpenLimit.id, enabled: false,
                                          revision: enabledOpenLimit.revision, confirmation: nil, origin: .interactive)
        guard case .deferRequired = eoResult else {
            return XCTFail("Expected active Hardcore Open Limit to return .deferRequired, got \(eoResult)")
        }

        // 4. Non-cooling Usage Cooldown turn-off requires 1-hour Edit Delay.
        let (cooldowns, _, _) = makeCooldownHarness(h)
        let selection = try makeSelection("app.one")
        let created = try cooldowns.addRule(name: "Social", selection: selection, usageMinutes: 15, cooldownMinutes: 15).get()
        let cdResult = cooldowns.setEnabled(id: created.id, enabled: false, origin: .interactive, confirmed: false)
        guard case let .failure(.editDelayRequired(duration: cdDuration, action: .turnOff)) = cdResult else {
            return XCTFail("Expected Usage Cooldown .editDelayRequired, got \(cdResult)")
        }
        XCTAssertEqual(cdDuration, 3_600)
    }

    // MARK: - ED-U02: Strengthen / Cosmetic / Create Remain Immediate

    func testEDU02_6HourDelayAllowsImmediateStrengthenCosmeticEnableAndCreate() throws {
        let h = try RuleHarness(); defer { h.clean() }
        let installed = installMany([
            inactiveSchedule(tier: .easy),
            inactiveSchedule(id: "paused", name: "Paused", tier: .easy, enabled: false)
        ], in: h)
        let schedule = installed[0]
        let disabled = installed[1]
        armEditDelay(.hours6, in: h)
        let arbiter = FlintRuleArbiter(environment: h.environment)

        // Strengthen (longer window with same startMinuteOfDay) applies immediately (no Edit Delay).
        var stronger = schedule; stronger.schedule.endHour = 23
        let strengthenRes = arbiter.upsert(stronger, confirmation: nil, origin: .interactive)
        switch strengthenRes {
        case .applied: break
        case let .confirmationRequired(ticket, _):
            XCTAssertEqual(arbiter.upsert(stronger, confirmation: ticket, origin: .interactive), .applied)
        default:
            return XCTFail("Expected immediate apply (no Edit Delay) for strengthen, got \(strengthenRes)")
        }

        // Cosmetic rename applies immediately.
        var renamed = try XCTUnwrap(h.load(FlintScheduleRule.self).first { $0.id == schedule.id })
        renamed.name = "Late Night"
        XCTAssertEqual(arbiter.upsert(renamed, confirmation: nil, origin: .interactive), .applied)

        // Re-enabling a disabled rule applies immediately.
        XCTAssertEqual(arbiter.setEnabled(FlintScheduleRule.self, id: disabled.id, enabled: true,
                                          revision: disabled.revision, confirmation: nil, origin: .interactive), .applied)

        // Creating a new Easy rule applies immediately.
        let fresh = inactiveSchedule(id: "fresh", name: "Fresh", startHour: 20, endHour: 21, tier: .easy)
        XCTAssertEqual(arbiter.upsert(fresh, confirmation: nil, creating: true, origin: .interactive), .applied)
    }

    // MARK: - ED-U03: Monotonic Progression & Clean Application

    func testEDU03_15MinuteDelayStaysEnabledAt14m59sAndAppliesAt15m01s() throws {
        let h = try RuleHarness(); defer { h.clean() }
        let schedule = h.install(inactiveSchedule(tier: .easy))
        armEditDelay(.minutes15, in: h)
        let arbiter = FlintRuleArbiter(environment: h.environment)

        guard case let .editDelayRequired(ticket, 900, .turnOff) = arbiter.setEnabled(
            FlintScheduleRule.self, id: schedule.id, enabled: false, revision: schedule.revision,
            confirmation: nil, origin: .interactive
        ) else { return XCTFail("Expected 15m editDelayRequired") }
        guard case .queued = arbiter.setEnabled(
            FlintScheduleRule.self, id: schedule.id, enabled: false, revision: schedule.revision,
            confirmation: ticket, origin: .interactive
        ) else { return XCTFail("Expected queued") }

        // At 14m59s, still enabled with pendingEditDelay intact.
        h.advance(14 * 60 + 59)
        XCTAssertTrue(arbiter.applyQueued(FlintScheduleRule.self, allowHostDeletes: true))
        let beforeExpiry = try XCTUnwrap(h.load(FlintScheduleRule.self).first)
        XCTAssertTrue(beforeExpiry.enabled)
        XCTAssertNotNil(beforeExpiry.protection?.pendingEditDelay)

        // At 15m01s, commits disabled and clears pendingEditDelay.
        h.advance(2)
        XCTAssertTrue(arbiter.applyQueued(FlintScheduleRule.self, allowHostDeletes: true))
        let afterExpiry = try XCTUnwrap(h.load(FlintScheduleRule.self).first)
        XCTAssertFalse(afterExpiry.enabled)
        XCTAssertNil(afterExpiry.protection?.pendingEditDelay)
    }

    // MARK: - ED-U04: Delete Cancel, Atomic Host Commit & Veto

    func testEDU04_DeleteCancelHostCommitAndVeto() throws {
        // (a) Queue 1h delete, cancel at 10m -> rule stays intact, discardDeletes untouched.
        let h = try RuleHarness(); defer { h.clean() }
        let schedule = h.install(inactiveSchedule(tier: .easy))
        armEditDelay(.hour1, in: h)
        let arbiter = FlintRuleArbiter(environment: h.environment)

        guard case let .editDelayRequired(ticket, 3_600, .delete) = arbiter.delete(
            FlintScheduleRule.self, id: schedule.id, revision: schedule.revision,
            confirmation: nil, origin: .interactive
        ) else { return XCTFail("Expected delete editDelayRequired") }
        guard case .queued = arbiter.delete(
            FlintScheduleRule.self, id: schedule.id, revision: schedule.revision,
            confirmation: ticket, origin: .interactive
        ) else { return XCTFail("Expected delete queued") }

        h.advance(10 * 60)
        let queued = try XCTUnwrap(h.load(FlintScheduleRule.self).first)
        let queuedProtection = try XCTUnwrap(queued.protection)
        XCTAssertEqual(arbiter.cancelQueued(FlintScheduleRule.self, id: schedule.id, expected: queuedProtection), .applied)
        let afterCancel = try XCTUnwrap(h.load(FlintScheduleRule.self).first)
        XCTAssertNil(afterCancel.protection?.pendingEditDelay)
        XCTAssertNil(afterCancel.protection?.queuedChange)

        // (b) Re-queue delete, mature 1h, commit atomically on host when unblocked -> deleted.
        guard case let .editDelayRequired(ticket2, 3_600, .delete) = arbiter.delete(
            FlintScheduleRule.self, id: afterCancel.id, revision: afterCancel.revision,
            confirmation: nil, origin: .interactive
        ) else { return XCTFail() }
        guard case .queued = arbiter.delete(
            FlintScheduleRule.self, id: afterCancel.id, revision: afterCancel.revision,
            confirmation: ticket2, origin: .interactive
        ) else { return XCTFail() }
        h.advance(3_601)
        XCTAssertTrue(arbiter.applyQueued(FlintScheduleRule.self, allowHostDeletes: true))
        XCTAssertTrue(h.load(FlintScheduleRule.self).isEmpty)

        // (c) Vetoed host delete (another active open limit blocks deletion) -> retained with .deleteVetoed, returns true.
        let s2 = h.install(inactiveSchedule(id: "bedtime-2", name: "Bedtime 2", tier: .easy))
        guard case let .editDelayRequired(ticket3, 3_600, .delete) = arbiter.delete(
            FlintScheduleRule.self, id: s2.id, revision: s2.revision,
            confirmation: nil, origin: .interactive
        ) else { return XCTFail() }
        guard case .queued = arbiter.delete(
            FlintScheduleRule.self, id: s2.id, revision: s2.revision,
            confirmation: ticket3, origin: .interactive
        ) else { return XCTFail() }
        // Install an active blocker (enabled open limit) before maturity.
        h.install(FlintOpenLimitRule(id: "blocker", name: "Blocker", opensAllowed: 5,
                                     enabled: true, protection: .init(timeZoneID: "UTC")))
        h.advance(3_601)
        XCTAssertTrue(arbiter.applyQueued(FlintScheduleRule.self, allowHostDeletes: true))
        let retained = try XCTUnwrap(h.load(FlintScheduleRule.self).first { $0.id == s2.id })
        XCTAssertEqual(retained.protection?.pendingEditDelay?.status, .deleteVetoed)
    }

    // MARK: - ED-U05: Wall-Clock & Timezone Immunity

    func testEDU05_WallJumpForwardBackwardAndTimezoneShiftCannotShortenDelay() throws {
        let h = try RuleHarness(); defer { h.clean() }
        let schedule = h.install(inactiveSchedule(tier: .easy))
        armEditDelay(.hour1, in: h)
        let arbiter = FlintRuleArbiter(environment: h.environment)

        guard case let .editDelayRequired(ticket, 3_600, .turnOff) = arbiter.setEnabled(
            FlintScheduleRule.self, id: schedule.id, enabled: false, revision: schedule.revision,
            confirmation: nil, origin: .interactive
        ) else { return XCTFail() }
        guard case .queued = arbiter.setEnabled(
            FlintScheduleRule.self, id: schedule.id, enabled: false, revision: schedule.revision,
            confirmation: ticket, origin: .interactive
        ) else { return XCTFail() }

        // Jump wall clock +24h while monotonic advances only +10s.
        h.now.addTimeInterval(86_400)
        h.monotonic += 10
        XCTAssertTrue(arbiter.applyQueued(FlintScheduleRule.self, allowHostDeletes: true))
        var current = try XCTUnwrap(h.load(FlintScheduleRule.self).first)
        XCTAssertTrue(current.enabled)
        XCTAssertEqual(try XCTUnwrap(current.protection?.pendingEditDelay?.anchor.remaining(at: .init(clock: h.clock))), 3_590, accuracy: 0.5)

        // Jump wall clock -2h while monotonic advances +10s.
        h.now.addTimeInterval(-7_200)
        h.monotonic += 10
        XCTAssertTrue(arbiter.applyQueued(FlintScheduleRule.self, allowHostDeletes: true))
        current = try XCTUnwrap(h.load(FlintScheduleRule.self).first)
        XCTAssertTrue(current.enabled)

        // Shift timezone (DST-style offset) while monotonic advances +10s -> total monotonic +30s -> 3570s left.
        let shiftedClock = FlintClock(
            now: { h.now },
            monotonic: { h.monotonic + 10 },
            bootSessionID: { h.boot },
            calendar: {
                var c = Calendar(identifier: .gregorian)
                c.timeZone = TimeZone(identifier: "America/New_York")!
                return c
            }
        )
        let remaining = try XCTUnwrap(current.protection?.pendingEditDelay?.anchor.remaining(at: .init(clock: shiftedClock)))
        XCTAssertEqual(remaining, 3_570, accuracy: 0.5)
    }

    // MARK: - ED-U06: Reboot Survival & Checkpointing

    func testEDU06_24HourDelayCheckpointsAt4hAndReanchors20hAfterReboot() throws {
        let h = try RuleHarness(); defer { h.clean() }
        let schedule = h.install(inactiveSchedule(tier: .easy))
        armEditDelay(.hours24, in: h)
        let arbiter = FlintRuleArbiter(environment: h.environment)

        guard case let .editDelayRequired(ticket, 86_400, .turnOff) = arbiter.setEnabled(
            FlintScheduleRule.self, id: schedule.id, enabled: false, revision: schedule.revision,
            confirmation: nil, origin: .interactive
        ) else { return XCTFail() }
        guard case .queued = arbiter.setEnabled(
            FlintScheduleRule.self, id: schedule.id, enabled: false, revision: schedule.revision,
            confirmation: ticket, origin: .interactive
        ) else { return XCTFail() }

        // Advance 4 hours and reconcile -> checkpoints remaining = 20h.
        h.advance(4 * 3_600)
        XCTAssertTrue(arbiter.applyQueued(FlintScheduleRule.self, allowHostDeletes: true))
        let checkpointed = try XCTUnwrap(h.load(FlintScheduleRule.self).first?.protection?.pendingEditDelay)
        XCTAssertEqual(checkpointed.anchor.remainingSeconds, 20 * 3_600, accuracy: 1)
        XCTAssertFalse(checkpointed.anchor.reanchoredAfterReboot)

        // Simulate genuine reboot: new boot UUID, monotonic resets to 120s, wall clock advances 30m.
        h.boot = UUID().uuidString
        h.monotonic = 120
        h.now.addTimeInterval(1_800)
        XCTAssertTrue(arbiter.applyQueued(FlintScheduleRule.self, allowHostDeletes: true))
        let afterReboot = try XCTUnwrap(h.load(FlintScheduleRule.self).first)
        XCTAssertTrue(afterReboot.enabled)
        XCTAssertEqual(afterReboot.protection?.pendingEditDelay?.anchor.reanchoredAfterReboot, true)
        XCTAssertEqual(try XCTUnwrap(afterReboot.protection?.pendingEditDelay?.anchor.remaining(at: .init(clock: h.clock))), 20 * 3_600, accuracy: 1)

        // Advance 19h59m on new boot -> still enabled.
        h.advance(20 * 3_600 - 60)
        XCTAssertTrue(arbiter.applyQueued(FlintScheduleRule.self, allowHostDeletes: true))
        XCTAssertTrue(try XCTUnwrap(h.load(FlintScheduleRule.self).first).enabled)

        // Advance final 61s -> commits disabled.
        h.advance(61)
        XCTAssertTrue(arbiter.applyQueued(FlintScheduleRule.self, allowHostDeletes: true))
        XCTAssertFalse(try XCTUnwrap(h.load(FlintScheduleRule.self).first).enabled)
    }

    // MARK: - ED-U07: Active Window Overlap

    func testEDU07_PendingDelayOverlappingActiveOccurrenceDefersUntilWindowEnd() throws {
        let h = try RuleHarness(); defer { h.clean() }
        // Start at 21:30 UTC; Hardcore schedule is 22:00-23:00 UTC.
        h.now = ISO8601DateFormatter().date(from: "2026-10-28T21:30:00Z")!
        let schedule = h.install(inactiveSchedule(startHour: 22, endHour: 23, tier: .hardcore))
        armEditDelay(.hour1, in: h)
        let arbiter = FlintRuleArbiter(environment: h.environment)

        guard case let .editDelayRequired(ticket, 3_600, .turnOff) = arbiter.setEnabled(
            FlintScheduleRule.self, id: schedule.id, enabled: false, revision: schedule.revision,
            confirmation: nil, origin: .interactive
        ) else { return XCTFail() }
        guard case .queued = arbiter.setEnabled(
            FlintScheduleRule.self, id: schedule.id, enabled: false, revision: schedule.revision,
            confirmation: ticket, origin: .interactive
        ) else { return XCTFail() }

        // Advance to 22:35 UTC (65 min elapsed, inside active 22:00-23:00 window).
        h.advance(65 * 60)
        XCTAssertTrue(arbiter.applyQueued(FlintScheduleRule.self, allowHostDeletes: true))
        let midWindow = try XCTUnwrap(h.load(FlintScheduleRule.self).first)
        XCTAssertTrue(midWindow.enabled)
        XCTAssertEqual(midWindow.protection?.pendingEditDelay?.status, .deferredToActiveOccurrence)

        // Advance to 23:00:01 UTC (after occurrence end) -> applies cleanly.
        h.advance(25 * 60 + 1)
        XCTAssertTrue(arbiter.applyQueued(FlintScheduleRule.self, allowHostDeletes: true))
        let afterWindow = try XCTUnwrap(h.load(FlintScheduleRule.self).first)
        XCTAssertFalse(afterWindow.enabled)
        XCTAssertNil(afterWindow.protection?.pendingEditDelay)
    }

    // MARK: - ED-U08: Setting Self-Protection

    func testEDU08_ReducingSettingWaitsCurrentDurationWhileIncreasingAppliesImmediately() throws {
        let h = try RuleHarness(); defer { h.clean() }
        armEditDelay(.hours6, in: h)
        let store = makeEditDelayStore(h)

        // (a) Reducing 6h -> Off requires confirmation and queues a 6h pending setting change while enforcing 6h.
        let confirmOff = store.requestChange(to: .off, confirmed: false, origin: .interactive)
        guard case .confirmationRequired(target: .off, current: .hours6, delaySeconds: 21_600?) = confirmOff else {
            return XCTFail("Expected confirmationRequired for 6h -> Off, got \(confirmOff)")
        }
        let queuedOff = store.requestChange(to: .off, confirmed: true, origin: .interactive)
        guard case let .queued(cfg) = queuedOff else { return XCTFail("Expected queued, got \(queuedOff)") }
        XCTAssertEqual(cfg.duration, .hours6)
        XCTAssertEqual(cfg.pendingChange?.target, .off)
        XCTAssertEqual(store.readState().requiredDelaySeconds, 21_600)

        // Reducing 6h -> 15m while already pending replaces/queues with 6h delay.
        XCTAssertEqual(store.cancelPendingChange(origin: .interactive), .applied(FlintEditDelayConfig(duration: .hours6)))
        let queued15 = store.requestChange(to: .minutes15, confirmed: true, origin: .interactive)
        guard case let .queued(cfg15) = queued15 else { return XCTFail() }
        XCTAssertEqual(cfg15.pendingChange?.target, .minutes15)
        XCTAssertEqual(store.readState().requiredDelaySeconds, 21_600)

        // (b) Increasing 6h -> 24h requires confirmation, then applies immediately (clearing pending reduction).
        let confirm24 = store.requestChange(to: .hours24, confirmed: false, origin: .interactive)
        guard case .confirmationRequired(target: .hours24, current: .hours6, delaySeconds: nil) = confirm24 else {
            return XCTFail("Expected immediate confirmationRequired for 6h -> 24h, got \(confirm24)")
        }
        let applied24 = store.requestChange(to: .hours24, confirmed: true, origin: .interactive)
        guard case let .applied(cfg24) = applied24 else { return XCTFail() }
        XCTAssertEqual(cfg24.duration, .hours24)
        XCTAssertNil(cfg24.pendingChange)
    }

    // MARK: - ED-U09: Fail-Closed Corruption & Unreadable Storage

    func testEDU09_CorruptEditDelayJSONAndUnreadableDefaultsFailClosedWith24h() throws {
        let h = try RuleHarness(); defer { h.clean() }
        let schedule = h.install(inactiveSchedule(tier: .easy))
        armEditDelay(.minutes15, in: h)

        // Corrupt editDelay field inside ledger.json while keeping valid JSON object.
        let ledgerFile = h.directory.appendingPathComponent("ledger/ledger.json")
        let raw = try Data(contentsOf: ledgerFile)
        var obj = try XCTUnwrap(JSONSerialization.jsonObject(with: raw) as? [String: Any])
        obj["editDelay"] = "corrupt-not-an-object"
        let broken = try JSONSerialization.data(withJSONObject: obj)
        try broken.write(to: ledgerFile, options: .atomic)

        let store = makeEditDelayStore(h)
        XCTAssertEqual(store.readState(), .unavailable)
        XCTAssertEqual(store.readState().requiredDelaySeconds, 86_400)

        // Attempting to turn off inactive Easy schedule fails closed with 24-hour Edit Delay!
        let arbiter = FlintRuleArbiter(environment: h.environment)
        let result = arbiter.setEnabled(FlintScheduleRule.self, id: schedule.id, enabled: false,
                                        revision: schedule.revision, confirmation: nil, origin: .interactive)
        guard case let .editDelayRequired(_, duration, .turnOff) = result else {
            return XCTFail("Expected fail-closed 24h editDelayRequired on corrupt ledger, got \(result)")
        }
        XCTAssertEqual(duration, 86_400)

        // Missing ledger AFTER Edit Delay was configured also fails closed as .unavailable.
        h.ledgerAvailable = false
        XCTAssertEqual(store.readState(), .unavailable)
    }

    // MARK: - ED-U10: Authority, Removal Guard Independence & Recovery Precedence

    func testEDU10_BackgroundOriginRejectedRemovalGuardUnaffectedAndRecoveryAligned() throws {
        let h = try RuleHarness(); defer { h.clean() }
        let schedule = h.install(inactiveSchedule(tier: .easy))
        armEditDelay(.hour1, in: h)
        let store = makeEditDelayStore(h)
        let arbiter = FlintRuleArbiter(environment: h.environment)

        // (a) origin: .background rejected unconditionally (without AND with confirmation) across Store, Arbiter, Cooldowns.
        XCTAssertEqual(store.requestChange(to: .off, confirmed: false, origin: .background), .interactiveOriginRequired)
        XCTAssertEqual(store.requestChange(to: .off, confirmed: true, origin: .background), .interactiveOriginRequired)
        XCTAssertEqual(store.cancelPendingChange(origin: .background), .interactiveOriginRequired)

        let bgNoConfirm = arbiter.setEnabled(FlintScheduleRule.self, id: schedule.id, enabled: false,
                                             revision: schedule.revision, confirmation: nil, origin: .background)
        XCTAssertFalse(bgNoConfirm.didSave)
        guard case .editDelayRequired = bgNoConfirm else {
            return XCTFail("Expected .editDelayRequired refusal for background origin without confirmation, got \(bgNoConfirm)")
        }
        guard case let .editDelayRequired(ticket, _, _) = arbiter.setEnabled(
            FlintScheduleRule.self, id: schedule.id, enabled: false, revision: schedule.revision,
            confirmation: nil, origin: .interactive
        ) else { return XCTFail() }
        let bgWithConfirm = arbiter.setEnabled(FlintScheduleRule.self, id: schedule.id, enabled: false,
                                               revision: schedule.revision, confirmation: ticket, origin: .background)
        XCTAssertFalse(bgWithConfirm.didSave)
        guard case .editDelayRequired = bgWithConfirm else {
            return XCTFail("Expected .editDelayRequired refusal for background origin even with valid ticket, got \(bgWithConfirm)")
        }
        XCTAssertNil(h.load(FlintScheduleRule.self).first?.protection?.pendingEditDelay)

        let (cooldowns, _, _) = makeCooldownHarness(h)
        let cd = try cooldowns.addRule(name: "Video", selection: try makeSelection("app.v"), usageMinutes: 10, cooldownMinutes: 10).get()
        XCTAssertEqual(cooldowns.setEnabled(id: cd.id, enabled: false, origin: .background, confirmed: false),
                       .failure(.editDelayRequired(duration: 3_600, action: .turnOff)))
        XCTAssertEqual(cooldowns.setEnabled(id: cd.id, enabled: false, origin: .background, confirmed: true),
                       .failure(.editDelayRequired(duration: 3_600, action: .turnOff)))
        if case .failure(.editDelayRequired(duration: 3_600, action: .delete)) = cooldowns.deleteRule(id: cd.id, origin: .background, confirmed: true) {
        } else { XCTFail("Expected deleteRule background origin to fail closed with editDelayRequired") }
        XCTAssertEqual(cooldowns.queueRemovalAfterCooldown(id: cd.id, origin: .background, confirmed: true),
                       .failure(.editDelayRequired(duration: 3_600, action: .turnOff)))
        XCTAssertNil(cooldowns.rules().first { $0.id == cd.id }?.pendingEditDelay)

        // (b) Arming Edit Delay does NOT arm FlintRemovalGuardOwner or make passEligibility active.
        let hasActiveSchedule = schedule.occurrence(at: h.now, clock: h.clock) != nil
        XCTAssertFalse(hasActiveSchedule)
        let passEligibility = FlintProtectionPolicy.passEligibility(.neverUsed, hasActiveCommitment: hasActiveSchedule)
        XCTAssertEqual(passEligibility, .nothingToRecover)

        // (c) Recovery precedence:
        // - .unavailable gate NEVER yields (Edit Delay remains enforced).
        var unavailableEnv = h.environment
        unavailableEnv.recoveryGate = { .unavailable }
        let unavailArbiter = FlintRuleArbiter(environment: unavailableEnv)
        guard case .editDelayRequired = unavailArbiter.setEnabled(
            FlintScheduleRule.self, id: schedule.id, enabled: false, revision: schedule.revision,
            confirmation: nil, origin: .interactive
        ) else { return XCTFail("Edit Delay must NOT yield under .unavailable recovery gate") }

        // - Seed real active recovery pass in ledger so BOTH env.recoveryGate AND FlintRuleDeletionGuard:69
        //   see `.suspended`. Non-delete FlintRuleArbiter edits & Edit Delay settings yield Edit Delay,
        //   while .delete stays blocked by FlintRuleDeletionGuard:69 and UsageCooldown returns .recoverySuspended.
        let passResult = try h.ledger.transaction { state -> Bool in
            let instant = FlintLedgerInstant(clock: h.clock)
            state.pass.usage = .used
            state.pass.lastOperationID = "pass-1"
            state.pass.cooldownRemaining = FlintProtectionConstants.passPeriod
            state.pass.recoveryRemaining = FlintProtectionConstants.passRecovery
            state.pass.checkpoint = instant
            let activeFocus = FlintActiveSession(name: "Focus", startedAt: h.now,
                                                 endsAt: h.now.addingTimeInterval(1_800),
                                                 breakLevel: .hardcore, monitorName: "focus")
            var rec = FlintPassRecovery(operationID: "pass-1", at: instant,
                                        scope: FlintPassScope(revision: "r1", sessions: [activeFocus], rules: [], stores: []),
                                        carrierName: FlintEmergencyPassController.carrierPrefix + "pass-1")
            rec.releasePending = false
            rec.eventPending = false
            state.emergencyRecovery = rec
            state.passLimitThresholds = [:]
            state.passSuppressedFocusOwners = []
            return true
        }.get()
        XCTAssertTrue(passResult)
        var suspendedEnv = h.environment
        suspendedEnv.recoveryGate = { FlintPassRecoveryGate.read(ledger: h.ledger, at: .init(clock: h.clock)) }
        let suspArbiter = FlintRuleArbiter(environment: suspendedEnv)
        let suspOff = suspArbiter.setEnabled(FlintScheduleRule.self, id: schedule.id, enabled: false,
                                             revision: schedule.revision, confirmation: nil, origin: .interactive)
        switch suspOff {
        case .applied: break
        case let .confirmationRequired(ticket, _):
            XCTAssertEqual(suspArbiter.setEnabled(FlintScheduleRule.self, id: schedule.id, enabled: false,
                                                  revision: schedule.revision, confirmation: ticket, origin: .interactive), .applied)
        default:
            return XCTFail("Expected Edit Delay to yield during .suspended recovery, got \(suspOff)")
        }
        let refreshed = try XCTUnwrap(h.load(FlintScheduleRule.self).first)
        XCTAssertFalse(refreshed.enabled)
        XCTAssertEqual(suspArbiter.delete(
            FlintScheduleRule.self, id: refreshed.id, revision: refreshed.revision,
            confirmation: nil, origin: .interactive
        ), .unavailable, "FlintRuleDeletionGuard:69 must refuse delete during .suspended recovery")
        XCTAssertEqual(h.load(FlintScheduleRule.self).map(\.id), [refreshed.id])

        XCTAssertEqual(cooldowns.setEnabled(id: cd.id, enabled: false, origin: .interactive, confirmed: false),
                       .failure(.recoverySuspended))

        let suspStore = makeEditDelayStore(h)
        XCTAssertEqual(suspStore.requestChange(to: .off, confirmed: true, origin: .interactive),
                       .applied(FlintEditDelayConfig(duration: .off)))
    }

    // MARK: - ED-U11: Sleep Mode Paired-Config Consistency

    func testEDU11_SleepModeInactiveDeleteKeepsConfigAlignedUntilHostCommit() throws {
        let h = try RuleHarness(); defer { h.clean() }
        // 12:00 UTC; default Sleep schedule is 22:00-07:00 (inactive).
        let sleep = FlintSleepRulesController(environment: h.environment)
        var initial = try XCTUnwrap(sleep.editorSnapshot()).config
        initial.enabled = true
        initial.sleepAssist = .windDown
        initial.nightBreakLevel = .easy
        XCTAssertEqual(sleep.save(initial, origin: .interactive), .applied)
        XCTAssertEqual(sleep.editorSnapshot()?.rules.count, 1)

        armEditDelay(.hour1, in: h)

        // Turning Sleep off deletes the inactive night rule -> requires Edit Delay.
        var turnOff = try XCTUnwrap(sleep.editorSnapshot()).config
        turnOff.enabled = false
        guard case let .editDelayRequired(ticket, 3_600, .delete) = sleep.save(turnOff, origin: .interactive) else {
            return XCTFail("Expected .editDelayRequired for turning off inactive Sleep")
        }
        let receipt = sleep.saveWithReceipt(turnOff, confirmation: ticket, origin: .interactive)
        guard case .queued = receipt.result else {
            return XCTFail("Expected .queued receipt for Sleep delete, got \(receipt.result)")
        }

        // While pending: flint.sleepConfig stays enabled, Sleep rule remains with pendingEditDelay, matchesSleep == true!
        let duringWait = try XCTUnwrap(sleep.editorSnapshot())
        XCTAssertTrue(duringWait.config.enabled)
        XCTAssertEqual(duringWait.rules.count, 1)
        XCTAssertEqual(duringWait.rules[0].protection?.pendingEditDelay?.action, .delete)
        XCTAssertTrue(FlintDesiredRules.matchesSleep(duringWait.config, rules: duringWait.rules))

        // Cancelling returns .applied and leaves Sleep cleanly enabled with no pending delay.
        let schedController = FlintSchedulesController(environment: h.environment)
        let expectedProt = try XCTUnwrap(duringWait.rules[0].protection)
        XCTAssertEqual(schedController.cancelQueuedChange(duringWait.rules[0].id, expected: expectedProt), .applied)
        let afterCancel = try XCTUnwrap(sleep.editorSnapshot())
        XCTAssertTrue(afterCancel.config.enabled)
        XCTAssertNil(afterCancel.rules.first?.protection?.pendingEditDelay)

        // Re-queue turn off, mature 1h, commit on host -> Sleep rule deleted AND flint.sleepConfig becomes disabled atomically.
        var turnOff2 = afterCancel.config
        turnOff2.enabled = false
        guard case let .editDelayRequired(ticket2, 3_600, .delete) = sleep.save(turnOff2, origin: .interactive) else {
            return XCTFail()
        }
        guard case .queued = sleep.save(turnOff2, confirmation: ticket2, origin: .interactive) else {
            return XCTFail()
        }
        h.advance(3_601)
        XCTAssertTrue(schedController.commitPendingEditDelays())
        let afterCommit = try XCTUnwrap(sleep.editorSnapshot())
        XCTAssertFalse(afterCommit.config.enabled)
        XCTAssertTrue(afterCommit.rules.isEmpty)
    }

    // MARK: - ED-U12: Cosmetic Rebase & Strengthen / resetMeter Closure

    func testEDU12_CosmeticRenameRebasesPendingDelayAndResetMeterIsGated() throws {
        let h = try RuleHarness(); defer { h.clean() }
        let schedule = h.install(inactiveSchedule(tier: .easy))
        armEditDelay(.hour1, in: h)
        let arbiter = FlintRuleArbiter(environment: h.environment)

        // Queue a pending Edit Delay turn-off on Schedule.
        guard case let .editDelayRequired(ticket, _, .turnOff) = arbiter.setEnabled(
            FlintScheduleRule.self, id: schedule.id, enabled: false, revision: schedule.revision,
            confirmation: nil, origin: .interactive
        ) else { return XCTFail() }
        guard case .queued = arbiter.setEnabled(
            FlintScheduleRule.self, id: schedule.id, enabled: false, revision: schedule.revision,
            confirmation: ticket, origin: .interactive
        ) else { return XCTFail() }

        // (a) Cosmetic rename preserves & rebases pendingEditDelay (baseRevision advances, renamed name inside snapshot).
        var renamed = try XCTUnwrap(h.load(FlintScheduleRule.self).first)
        let revBefore = renamed.revision
        renamed.name = "Bedtime Renamed"
        XCTAssertEqual(arbiter.upsert(renamed, confirmation: nil, origin: .interactive), .applied)
        let afterRename = try XCTUnwrap(h.load(FlintScheduleRule.self).first)
        XCTAssertEqual(afterRename.name, "Bedtime Renamed")
        XCTAssertEqual(afterRename.protection?.pendingEditDelay?.baseRevision, afterRename.revision)
        XCTAssertGreaterThan(afterRename.revision, revBefore)

        // (b) Strengthen on inactive Schedule (longer window, same start) supersedes & clears pendingEditDelay immediately.
        var stronger = afterRename
        stronger.schedule.endHour = 23
        let strengthenRes = arbiter.upsert(stronger, confirmation: nil, origin: .interactive)
        switch strengthenRes {
        case .applied: break
        case let .confirmationRequired(ticket, _):
            XCTAssertEqual(arbiter.upsert(stronger, confirmation: ticket, origin: .interactive), .applied)
        default:
            return XCTFail("Expected immediate apply for strengthen, got \(strengthenRes)")
        }
        let afterStrengthen = try XCTUnwrap(h.load(FlintScheduleRule.self).first)
        XCTAssertNil(afterStrengthen.protection?.pendingEditDelay)

        // (c) Usage Cooldown: cosmetic rename preserves pendingEditDelay, while monitoringChanged
        //     edit on an enabled metering rule (which would trigger resetMeter) is delayed!
        let (cooldowns, _, _) = makeCooldownHarness(h)
        let sel1 = try makeSelection("app.a")
        let sel2 = try makeSelection("app.a", "app.b")
        let cd = try cooldowns.addRule(name: "Feeds", selection: sel1, usageMinutes: 15, cooldownMinutes: 15).get()

        // Trying to shorten usageMinutes (monitoringChanged -> would resetMeter on enabled rule!) requires Edit Delay.
        let meterResetAttempt = cooldowns.updateRule(
            id: cd.id, name: "Feeds", selection: sel2, usageMinutes: 10, cooldownMinutes: 20,
            origin: .interactive, confirmed: false
        )
        guard case .failure(.editDelayRequired(duration: 3_600, action: .edit)) = meterResetAttempt else {
            return XCTFail("Expected monitoringChanged edit on enabled metering rule to require Edit Delay (no resetMeter bypass), got \(meterResetAttempt)")
        }

        // Queue turn-off on cooldown, then cosmetic rename preserves pendingEditDelay.
        _ = try cooldowns.setEnabled(id: cd.id, enabled: false, origin: .interactive, confirmed: true).get()
        let renamedCD = try cooldowns.updateRule(
            id: cd.id, name: "Feeds Renamed", selection: sel1, usageMinutes: 15, cooldownMinutes: 15,
            origin: .interactive, confirmed: false
        ).get()
        XCTAssertEqual(renamedCD.name, "Feeds Renamed")
        XCTAssertNotNil(renamedCD.pendingEditDelay)
    }

    // MARK: - ED-U13: Freeze-Path & Pre-Start Deferral Safety

    func testEDU13_FreezePathIsValidAndLatePreStartReconcileFailsSafe() throws {
        let h = try RuleHarness(); defer { h.clean() }
        // (a) Queue 1h turn-off at 21:30 on both Hardcore and Harder 22:00-23:00 schedules.
        h.now = ISO8601DateFormatter().date(from: "2026-10-28T21:30:00Z")!
        let installed = installMany([
            inactiveSchedule(id: "hc", name: "Hardcore", startHour: 22, endHour: 23, tier: .hardcore),
            inactiveSchedule(id: "hd", name: "Harder", startHour: 22, endHour: 23, tier: .harder)
        ], in: h)
        let hardcore = installed[0]
        let harder = installed[1]
        armEditDelay(.hour1, in: h)
        let arbiter = FlintRuleArbiter(environment: h.environment)

        for rule in [hardcore, harder] {
            guard case let .editDelayRequired(t, _, _) = arbiter.setEnabled(
                FlintScheduleRule.self, id: rule.id, enabled: false, revision: rule.revision,
                confirmation: nil, origin: .interactive
            ) else { return XCTFail() }
            guard case .queued = arbiter.setEnabled(
                FlintScheduleRule.self, id: rule.id, enabled: false, revision: rule.revision,
                confirmation: t, origin: .interactive
            ) else { return XCTFail() }
        }

        // At 22:00:00 intervalDidStart -> freezeOccurrencesResult succeeds (isValid == true!).
        h.advance(30 * 60)
        let currentRules = h.load(FlintScheduleRule.self)
        let frozen = try XCTUnwrap(h.environment.freezeOccurrencesResult(currentRules))
        XCTAssertEqual(frozen.rules.count, 2)
        XCTAssertTrue(frozen.rules.allSatisfy { $0.protection?.isValid == true })

        // At 22:35:00 -> BOTH Hardcore and Harder defer until 23:00.
        h.advance(35 * 60)
        XCTAssertTrue(arbiter.applyQueued(FlintScheduleRule.self, allowHostDeletes: true))
        let loaded = h.load(FlintScheduleRule.self)
        XCTAssertEqual(loaded.count, 2)
        for rule in loaded {
            XCTAssertTrue(rule.enabled)
            XCTAssertEqual(rule.protection?.pendingEditDelay?.status, .deferredToActiveOccurrence)
        }

        // (b) Pre-start expiry reconciled for the first time at 22:00:00 fails safe and defers to 23:00!
        let h2 = try RuleHarness(); defer { h2.clean() }
        h2.now = ISO8601DateFormatter().date(from: "2026-10-28T20:00:00Z")!
        let early = h2.install(inactiveSchedule(id: "early", name: "Early", startHour: 22, endHour: 23, tier: .hardcore))
        armEditDelay(.hour1, in: h2)
        let arbiter2 = FlintRuleArbiter(environment: h2.environment)
        guard case let .editDelayRequired(t, _, _) = arbiter2.setEnabled(
            FlintScheduleRule.self, id: early.id, enabled: false, revision: early.revision,
            confirmation: nil, origin: .interactive
        ) else { return XCTFail() }
        guard case .queued = arbiter2.setEnabled(
            FlintScheduleRule.self, id: early.id, enabled: false, revision: early.revision,
            confirmation: t, origin: .interactive
        ) else { return XCTFail() }
        // No reconcile at 21:00; first wake is at 22:00:00 (inside active window).
        h2.advance(2 * 3_600)
        XCTAssertTrue(arbiter2.applyQueued(FlintScheduleRule.self, allowHostDeletes: true))
        let deferred = try XCTUnwrap(h2.load(FlintScheduleRule.self).first)
        XCTAssertTrue(deferred.enabled)
        XCTAssertEqual(deferred.protection?.pendingEditDelay?.status, .deferredToActiveOccurrence)
    }

    // MARK: - ED-U14: Usage Cooldown Parity

    func testEDU14_UsageCooldownParityRemovalGuardRolloverAndCorruptIsolation() throws {
        let h = try RuleHarness(); defer { h.clean() }
        armEditDelay(.hours6, in: h)
        let (cooldowns, _, _) = makeCooldownHarness(h)
        let sel = try makeSelection("app.scroll")
        let rule = try cooldowns.addRule(name: "Scroll", selection: sel, usageMinutes: 15, cooldownMinutes: 1).get()

        // (a) queueRemovalAfterCooldown while non-cooling requires full 6h Edit Delay.
        guard case .failure(.editDelayRequired(duration: 21_600, action: .turnOff)) =
                cooldowns.queueRemovalAfterCooldown(id: rule.id, origin: .interactive, confirmed: false) else {
            return XCTFail("Expected 6h editDelayRequired for non-cooling queueRemovalAfterCooldown")
        }

        // Trigger 1-minute active cooldown -> queueRemovalAfterCooldown STILL requires full 6h Edit Delay!
        h.advance(15 * 60)
        cooldowns.reconcile(activity: rule.meterActivity, event: rule.thresholdEvent, reconcileRemovalGuard: false)
        guard case .failure(.editDelayRequired(duration: 21_600, action: .turnOff)) =
                cooldowns.queueRemovalAfterCooldown(id: rule.id, origin: .interactive, confirmed: false) else {
            return XCTFail("Expected 6h editDelayRequired even during 1-minute active cooldown")
        }
        // Confirm -> queued with 6h Edit Delay; after 1m cooldown ends, rule stays enabled until full 6h!
        let queued = try cooldowns.queueRemovalAfterCooldown(id: rule.id, origin: .interactive, confirmed: true).get()
        XCTAssertNotNil(queued.pendingEditDelay)
        h.advance(120)
        cooldowns.reconcile(reconcileRemovalGuard: false)
        let after1mCooldown = try XCTUnwrap(cooldowns.rules().first { $0.id == rule.id })
        XCTAssertFalse(after1mCooldown.cooling)
        XCTAssertTrue(after1mCooldown.enabled)
        XCTAssertNotNil(after1mCooldown.pendingEditDelay)

        // (b) Re-entering active cooldown before 6h maturity defers pendingEditDelay until cooldown ends.
        h.advance(6 * 3_600 - 150) // 30s before 6h maturity
        cooldowns.reconcile(activity: after1mCooldown.meterActivity, event: after1mCooldown.thresholdEvent, reconcileRemovalGuard: false)
        h.advance(45) // past 6h maturity, but mid-1m cooldown!
        cooldowns.reconcile(reconcileRemovalGuard: false)
        let deferred = try XCTUnwrap(cooldowns.rules().first { $0.id == rule.id })
        XCTAssertTrue(deferred.cooling)
        XCTAssertTrue(deferred.enabled)
        XCTAssertEqual(deferred.pendingEditDelay?.status, .deferredToActiveOccurrence)

        // Once 1m cooldown finishes, pending turn-off commits cleanly.
        h.advance(30)
        cooldowns.reconcile(reconcileRemovalGuard: false)
        let finished = try XCTUnwrap(cooldowns.rules().first { $0.id == rule.id })
        XCTAssertFalse(finished.enabled)
        XCTAssertNil(finished.pendingEditDelay)

        // (c) 23h55m meter-window rollover preserves pendingEditDelay.
        let rule2 = try cooldowns.addRule(name: "News", selection: try makeSelection("app.news"), usageMinutes: 15, cooldownMinutes: 5).get()
        armEditDelay(.hours24, in: h)
        _ = try cooldowns.setEnabled(id: rule2.id, enabled: false, origin: .interactive, confirmed: true).get()
        // Advance 23h56m (past 23h55m rollover, before 24h Edit Delay maturity) and fire meter intervalDidEnd.
        h.advance(23 * 3_600 + 56 * 60)
        cooldowns.reconcile(activity: rule2.meterActivity, event: nil, reconcileRemovalGuard: false)
        let afterRollover = try XCTUnwrap(cooldowns.rules().first { $0.id == rule2.id })
        XCTAssertTrue(afterRollover.enabled)
        XCTAssertNotNil(afterRollover.pendingEditDelay)

        // (d) Corrupt pendingEditDelay bytes decode to sentinel without breaking hasValidTiming or active cooldown!
        var activeCD = FlintUsageCooldownRule(name: "Active", selectionData: Data([1, 2, 3]), usageMinutes: 10, cooldownMinutes: 15, now: .init(clock: h.clock))
        activeCD.pending = false
        let encoded = try JSONEncoder().encode(activeCD)
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        json["pendingEditDelay"] = ["bad": true]
        let corruptBytes = try JSONSerialization.data(withJSONObject: json)
        let decoded = try JSONDecoder().decode(FlintUsageCooldownRule.self, from: corruptBytes)
        XCTAssertTrue(decoded.hasValidTiming)
        XCTAssertEqual(decoded.pendingEditDelay?.isCorrupt, true)
    }

    // MARK: - ED-U15: Delete Safety & Background vs Host Separation

    func testEDU15_BackgroundNeverDeletesHostDeletesAtomicallyAndVetoPreservesSiblings() throws {
        let h = try RuleHarness(); defer { h.clean() }
        let installed = installMany([
            inactiveSchedule(id: "s1", name: "Night", tier: .easy),
            inactiveSchedule(id: "s2", name: "Sibling", startHour: 19, endHour: 20, tier: .easy)
        ], in: h)
        let schedule = installed[0]
        let sibling = installed[1]
        armEditDelay(.minutes15, in: h)
        let arbiter = FlintRuleArbiter(environment: h.environment)
        let (cooldowns, _, _) = makeCooldownHarness(h)
        let cd = try cooldowns.addRule(name: "Clips", selection: try makeSelection("app.clips"), usageMinutes: 10, cooldownMinutes: 5).get()

        // Queue delete on Schedule and Usage Cooldown.
        guard case let .editDelayRequired(t, _, .delete) = arbiter.delete(
            FlintScheduleRule.self, id: schedule.id, revision: schedule.revision,
            confirmation: nil, origin: .interactive
        ) else { return XCTFail() }
        guard case .queued = arbiter.delete(
            FlintScheduleRule.self, id: schedule.id, revision: schedule.revision,
            confirmation: t, origin: .interactive
        ) else { return XCTFail() }
        _ = try cooldowns.deleteRule(id: cd.id, origin: .interactive, confirmed: true).get()

        // Advance past 15m maturity.
        h.advance(15 * 60 + 5)

        // (a) Background paths NEVER delete; they mark .readyForHostDelete.
        XCTAssertTrue(arbiter.applyQueued(FlintScheduleRule.self, allowHostDeletes: false))
        cooldowns.reconcile(reconcileRemovalGuard: false)
        let bgSched = try XCTUnwrap(h.load(FlintScheduleRule.self).first { $0.id == schedule.id })
        XCTAssertEqual(bgSched.protection?.pendingEditDelay?.status, .readyForHostDelete)
        let bgCD = try XCTUnwrap(cooldowns.rules().first { $0.id == cd.id })
        XCTAssertEqual(bgCD.pendingEditDelay?.status, .readyForHostDelete)

        // (b) Host commit deletes both atomically with zero self-veto; sibling untouched.
        XCTAssertTrue(arbiter.applyQueued(FlintScheduleRule.self, allowHostDeletes: true))
        XCTAssertTrue(cooldowns.commitMaturedHostDeletes())
        XCTAssertEqual(h.load(FlintScheduleRule.self).map(\.id), [sibling.id])
        XCTAssertTrue(cooldowns.rules().isEmpty)

        // (c) Vetoed host commit on Usage Cooldown retains rule with .deleteVetoed and returns true.
        let cd2 = try cooldowns.addRule(name: "Clips 2", selection: try makeSelection("app.c2"), usageMinutes: 10, cooldownMinutes: 5).get()
        _ = try cooldowns.deleteRule(id: cd2.id, origin: .interactive, confirmed: true).get()
        // Install an active blocker (enabled open limit) before maturity.
        h.install(FlintOpenLimitRule(id: "open-veto", name: "Open Veto", opensAllowed: 5,
                                     enabled: true, protection: .init(timeZoneID: "UTC")))
        h.advance(15 * 60 + 5)
        XCTAssertTrue(cooldowns.commitMaturedHostDeletes())
        let vetoedCD = try XCTUnwrap(cooldowns.rules().first { $0.id == cd2.id })
        XCTAssertEqual(vetoedCD.pendingEditDelay?.status, .deleteVetoed)
        XCTAssertEqual(h.load(FlintScheduleRule.self).map(\.id), [sibling.id])
    }

    // MARK: - ED-U16: iOS 27 boottime Fallback Compatibility

    func testEDU16_iOS27BoottimeFallbackHandlesWallShiftWithoutFalseRebootAndDetectsRealReboot() throws {
        var wall = Date(timeIntervalSince1970: 1_700_005_000)
        var mono: TimeInterval = 5_000
        var boot = "boottime:1700000000"
        let clock = FlintClock(now: { wall }, monotonic: { mono }, bootSessionID: { boot }, calendar: {
            var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c
        })

        var anchor = FlintEditDelayAnchor(duration: 3_600, instant: .init(clock: clock))

        // (a) Wall +2h causes iOS 27 boottime string to shift to boottime:1700007200 while monotonic advances +30s.
        wall.addTimeInterval(7_200)
        mono += 30
        boot = "boottime:1700007200"
        let nextInstant = FlintLedgerInstant(clock: clock)
        XCTAssertEqual(anchor.remaining(at: nextInstant), 3_570, accuracy: 0.5)
        let changed = anchor.checkpoint(at: nextInstant, throttleSeconds: 0, force: true)
        XCTAssertTrue(changed)
        XCTAssertFalse(anchor.reanchoredAfterReboot)
        XCTAssertEqual(anchor.remainingSeconds, 3_570, accuracy: 0.5)

        // (b) Genuine reboot: monotonic resets to 100s (< 5030s) -> triggers reboot re-anchor!
        mono = 100
        wall.addTimeInterval(600)
        boot = "boottime:1700012700"
        let rebootInstant = FlintLedgerInstant(clock: clock)
        XCTAssertTrue(anchor.checkpoint(at: rebootInstant, throttleSeconds: 0, force: true))
        XCTAssertTrue(anchor.reanchoredAfterReboot)
        XCTAssertEqual(anchor.remainingSeconds, 3_570, accuracy: 0.5)
    }

    // MARK: - ED-U17: Corrupt Recovery Reset & Setting Reduction Reboot Survival

    func testEDU17_CorruptDurable24hResetAndPendingSettingReductionSurviveReboot() throws {
        // (a) Corrupt .unavailable -> durable 24h reset persists across reload/reboot and clears to .off when writable.
        let h = try RuleHarness(); defer { h.clean() }
        armEditDelay(.hour1, in: h)
        let ledgerFile = h.directory.appendingPathComponent("ledger/ledger.json")
        let raw = try Data(contentsOf: ledgerFile)
        var obj = try XCTUnwrap(JSONSerialization.jsonObject(with: raw) as? [String: Any])
        obj["editDelay"] = "corrupt"
        try JSONSerialization.data(withJSONObject: obj).write(to: ledgerFile, options: .atomic)

        var writable = false
        let unwritableStore = makeEditDelayStore(h, writable: { writable })
        XCTAssertEqual(unwritableStore.readState(), .unavailable)
        XCTAssertEqual(unwritableStore.startUnavailableReset(confirmed: true, origin: .interactive), .unavailable)

        writable = true
        let store = makeEditDelayStore(h, writable: { writable })
        guard case let .queued(resetCfg) = store.startUnavailableReset(confirmed: true, origin: .interactive) else {
            return XCTFail("Expected durable 24h reset to queue when storage is writable")
        }
        XCTAssertEqual(resetCfg.duration, .hours24)
        XCTAssertEqual(resetCfg.pendingChange?.target, .off)
        XCTAssertEqual(resetCfg.pendingChange?.isResetFromUnavailable, true)

        // Checkpoint at 4h, reboot, verify 20h remains, then finish 20h -> clears cleanly to .off!
        h.advance(4 * 3_600)
        _ = store.reconcileSetting()
        h.boot = UUID().uuidString
        h.monotonic = 60
        _ = store.reconcileSetting()
        XCTAssertEqual(store.readState().config?.pendingChange?.anchor.reanchoredAfterReboot, true)
        h.advance(20 * 3_600 + 5)
        XCTAssertEqual(store.reconcileSetting(), .loaded(FlintEditDelayConfig(duration: .off)))
        // Verify matured 24h reset persisted on disk and does NOT resurrect after reboot (Blocker #3).
        let rawResetPersisted = try h.ledger.peek().get().editDelay
        XCTAssertEqual(rawResetPersisted?.duration, .off)
        XCTAssertNil(rawResetPersisted?.pendingChange)
        h.boot = UUID().uuidString
        h.monotonic = 40
        XCTAssertEqual(store.reconcileSetting(), .loaded(FlintEditDelayConfig(duration: .off)))
        XCTAssertNil(store.readState().requiredDelaySeconds)

        // (b) Pending 6h -> Off setting reduction checkpoints at 2h, re-anchors at 4h after reboot,
        //     keeps enforcing 6h until the remaining 4h expires, and persists .off on disk so a
        //     post-maturity reboot cannot resurrect the 6h delay (Blocker #3).
        armEditDelay(.hours6, in: h)
        guard case .queued = store.requestChange(to: .off, confirmed: true, origin: .interactive) else {
            return XCTFail()
        }
        h.advance(2 * 3_600)
        _ = store.reconcileSetting()
        XCTAssertEqual(store.readState().requiredDelaySeconds, 21_600)

        h.boot = UUID().uuidString
        h.monotonic = 90
        _ = store.reconcileSetting()
        let reanchored = try XCTUnwrap(store.readState().config?.pendingChange?.anchor)
        XCTAssertTrue(reanchored.reanchoredAfterReboot)
        XCTAssertEqual(reanchored.remainingSeconds, 4 * 3_600, accuracy: 1)
        XCTAssertEqual(store.readState().requiredDelaySeconds, 21_600)

        h.advance(4 * 3_600 - 10)
        XCTAssertEqual(store.reconcileSetting().requiredDelaySeconds, 21_600)
        h.advance(15)
        XCTAssertEqual(store.reconcileSetting(), .loaded(FlintEditDelayConfig(duration: .off)))
        let rawOnDisk = try h.ledger.peek().get().editDelay
        XCTAssertEqual(rawOnDisk?.duration, .off)
        XCTAssertNil(rawOnDisk?.pendingChange)
        // Post-maturity reboot must stay .off (never resurrect 6h delay).
        h.boot = UUID().uuidString
        h.monotonic = 50
        XCTAssertEqual(store.reconcileSetting(), .loaded(FlintEditDelayConfig(duration: .off)))
        XCTAssertNil(store.readState().requiredDelaySeconds)
    }

    // MARK: - Consolidated Fix Pass Regressions (Blockers #1-#9 & Nits 1-2)

    func testBlocker1_MixedBatchActiveHarderPlusInactiveEditDelayNeverBypassesHarderGate() throws {
        let h = try RuleHarness(); defer { h.clean() }
        // 12:00 UTC: work-harder (09:00-17:00 .harder) is ACTIVE; night-easy (21:00-22:00 .easy) is INACTIVE.
        let installed = installMany([
            inactiveSchedule(id: "work-harder", name: "Work Harder", startHour: 9, endHour: 17, tier: .harder),
            inactiveSchedule(id: "night-easy", name: "Night Easy", startHour: 21, endHour: 22, tier: .easy)
        ], in: h)
        var workOff = installed[0]; workOff.enabled = false
        var nightOff = installed[1]; nightOff.enabled = false

        armEditDelay(.hour1, in: h)
        let controller = FlintSchedulesController(environment: h.environment)

        // Pass 1: returns .editDelayRequired with work-harder explicitly deferred until occurrence end.
        let first = controller.applyBatch([workOff, nightOff], confirmation: nil, origin: .interactive)
        guard case let .editDelayRequired(ticket, duration, _) = first else {
            return XCTFail("Expected .editDelayRequired for mixed batch, got \(first)")
        }
        XCTAssertEqual(duration, 3_600)
        let workPreview = try XCTUnwrap(ticket.preview.first { $0.id == "work-harder" })
        XCTAssertNotNil(workPreview.deferredUntil, "Active Harder rule must be deferred in batch preview")
        XCTAssertTrue(workPreview.offersEarlierHarderEdit)

        // Pass 2: active Harder rule MUST stay enabled with queuedChange (never turned off immediately!).
        let second = controller.applyBatch([workOff, nightOff], confirmation: ticket, origin: .interactive)
        guard case .queued = second else {
            return XCTFail("Expected .queued on confirmed mixed batch, got \(second)")
        }
        let after = h.load(FlintScheduleRule.self)
        let savedWork = try XCTUnwrap(after.first { $0.id == "work-harder" })
        let savedNight = try XCTUnwrap(after.first { $0.id == "night-easy" })
        XCTAssertTrue(savedWork.enabled, "Active Harder rule must NOT be disabled immediately in mixed batch")
        XCTAssertNotNil(savedWork.protection?.queuedChange, "Active Harder rule must be deferred until occurrence end")
        XCTAssertTrue(savedNight.enabled, "Inactive Easy rule must wait for Edit Delay")
        XCTAssertNotNil(savedNight.protection?.pendingEditDelay)
    }

    func testBlocker2_CorruptFailClosedStateSurvivesUnrelatedLedgerWritesAndRenames() throws {
        let h = try RuleHarness(); defer { h.clean() }
        armEditDelay(.hour1, in: h)
        let store = makeEditDelayStore(h)
        let (cooldowns, _, _) = makeCooldownHarness(h)
        let arbiter = FlintRuleArbiter(environment: h.environment)

        // Path (a): Corrupt editDelay JSON survives an unrelated ledger.transaction (persisted editDelayCorrupt).
        let ledgerFile = h.directory.appendingPathComponent("ledger/ledger.json")
        var rawObj = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: ledgerFile)) as? [String: Any])
        rawObj["editDelay"] = "corrupt-bytes"
        try JSONSerialization.data(withJSONObject: rawObj).write(to: ledgerFile, options: .atomic)
        XCTAssertEqual(store.readState(), .unavailable)

        // Perform an unrelated ledger transaction that re-encodes FlintLedgerState.
        let txOK = try h.ledger.transaction { state -> Bool in
            state.remember(.init(id: "unrelated-op", kind: "test", result: "ok", at: h.now))
            return true
        }.get()
        XCTAssertTrue(txOK)
        XCTAssertEqual(store.readState(), .unavailable, "Unrelated ledger write must NOT wipe corrupt editDelay to .absent")
        XCTAssertEqual(try h.ledger.peek().get().editDelayCorrupt, true)

        // Even if editDelay & editDelayCorrupt were stripped while configuredMarker == true, both store and cooldown fail closed to 24h!
        var strippedObj = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: ledgerFile)) as? [String: Any])
        strippedObj.removeValue(forKey: "editDelay")
        strippedObj.removeValue(forKey: "editDelayCorrupt")
        try JSONSerialization.data(withJSONObject: strippedObj).write(to: ledgerFile, options: .atomic)
        XCTAssertEqual(store.readState(), .unavailable, "Configured marker with missing editDelay must fail closed")
        XCTAssertEqual(store.requestChange(to: .off, confirmed: true, origin: .interactive), .unavailable)

        // Reset cleanly via durable 24h reset, advance 24h, so Edit Delay setting itself is .off.
        guard case .queued = store.startUnavailableReset(confirmed: true, origin: .interactive) else {
            return XCTFail()
        }
        h.advance(86_405)
        XCTAssertEqual(store.reconcileSetting(), .loaded(FlintEditDelayConfig(duration: .off)))

        // Also verify Usage Cooldown fails closed to 24h when rulesEnvironment != nil && defaults == nil.
        let cdForNilDefaults = try cooldowns.addRule(
            name: "NilDefaults", selection: try makeSelection("app.nd"), usageMinutes: 10, cooldownMinutes: 5
        ).get()
        var nilDefaultsRulesEnv = h.environment
        nilDefaultsRulesEnv.defaults = nil
        let nilDefaultsCDEnv = FlintUsageEngineEnvironment(
            ledger: { h.ledger },
            clock: h.clock,
            rulesEnvironment: nilDefaultsRulesEnv,
            wait: { h.advance($0) },
            isAuthorizedForSetup: { true },
            isAuthorizedForEnforcement: { true },
            registeredActivities: { [] },
            hasMonitorEvent: { _, _ in false },
            ensureMonitor: { _, _ in true },
            stopMonitors: { _ in },
            applyShield: { _, _ in true },
            publishStatus: {},
            recordHealth: { _, _ in }
        )
        let nilDefaultsCDController = FlintUsageCooldownController(environment: nilDefaultsCDEnv)
        guard case .failure(.editDelayRequired(duration: 86_400, action: .turnOff)) =
                nilDefaultsCDController.setEnabled(id: cdForNilDefaults.id, enabled: false, origin: .interactive, confirmed: false) else {
            return XCTFail("Expected 24h fail-closed Edit Delay when rulesEnvironment.defaults == nil")
        }

        // Path (b): Usage Cooldown corrupt pendingEditDelay survives cosmetic rename / encode round-trip.
        let cd = try cooldowns.addRule(name: "CorruptCD", selection: try makeSelection("app.ccd"), usageMinutes: 10, cooldownMinutes: 5).get()
        var cdLedger = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: ledgerFile)) as? [String: Any])
        var ucDict = try XCTUnwrap(cdLedger["usageCooldowns"] as? [String: Any])
        var ucRules = try XCTUnwrap(ucDict["rules"] as? [[String: Any]])
        let cdPos = try XCTUnwrap(ucRules.firstIndex { ($0["id"] as? String) == cd.id })
        ucRules[cdPos]["pendingEditDelay"] = ["bad": 123]
        ucDict["rules"] = ucRules
        cdLedger["usageCooldowns"] = ucDict
        try JSONSerialization.data(withJSONObject: cdLedger).write(to: ledgerFile, options: .atomic)

        // Cosmetic rename re-encodes the cooldown rule; corruptSentinel MUST persist on disk!
        let renamedCD = try cooldowns.updateRule(
            id: cd.id, name: "CorruptCD Renamed",
            selection: try makeSelection("app.ccd"),
            usageMinutes: 10, cooldownMinutes: 5,
            origin: .interactive, confirmed: false
        ).get()
        XCTAssertEqual(renamedCD.pendingEditDelay?.isCorrupt, true)
        let reloadedCD = try XCTUnwrap(cooldowns.rules().first { $0.id == cd.id })
        XCTAssertEqual(reloadedCD.pendingEditDelay?.isCorrupt, true, "Corrupt pendingEditDelay must survive encode/rename")
        guard case .failure(.editDelayRequired(duration: 86_400, action: .turnOff)) =
                cooldowns.setEnabled(id: cd.id, enabled: false, origin: .interactive, confirmed: false) else {
            return XCTFail("Expected 24h fail-closed gate to remain after cosmetic rename of corrupt cooldown")
        }

        // Path (c): Schedule corrupt pendingEditDelay survives cosmetic rename in FlintRuleArbiter.successor.
        let sched = h.install(inactiveSchedule(id: "corrupt-sched", name: "Corrupt Sched", tier: .easy))
        let schedRaw = try XCTUnwrap(h.defaults.scheduleBytes)
        var schedArr = try XCTUnwrap(JSONSerialization.jsonObject(with: schedRaw) as? [[String: Any]])
        let schedPos = try XCTUnwrap(schedArr.firstIndex { ($0["id"] as? String) == sched.id })
        var protDict = try XCTUnwrap(schedArr[schedPos]["protection"] as? [String: Any])
        protDict["pendingEditDelay"] = ["bad": true]
        schedArr[schedPos]["protection"] = protDict
        try h.defaults.replacePairField("rules", with: try JSONSerialization.data(withJSONObject: schedArr))

        var renamedSched = try XCTUnwrap(h.load(FlintScheduleRule.self).first { $0.id == sched.id })
        XCTAssertEqual(renamedSched.protection?.pendingEditDelay?.isCorrupt, true)
        renamedSched.name = "Corrupt Sched Renamed"
        XCTAssertEqual(arbiter.upsert(renamedSched, confirmation: nil, origin: .interactive), .applied)

        let reloadedSched = try XCTUnwrap(h.load(FlintScheduleRule.self).first { $0.id == sched.id })
        XCTAssertEqual(reloadedSched.protection?.pendingEditDelay?.isCorrupt, true,
                       "Corrupt pendingEditDelay on schedule must survive cosmetic rename")
        guard case .editDelayRequired(_, 86_400, .turnOff) = arbiter.setEnabled(
            FlintScheduleRule.self, id: reloadedSched.id, enabled: false,
            revision: reloadedSched.revision, confirmation: nil, origin: .interactive
        ) else {
            return XCTFail("Expected 24h fail-closed gate to remain after cosmetic rename of corrupt schedule")
        }
    }

    func testBlocker4_SleepPartialCancelKeepsSchedulesHealthyAndEditHasNoConfigDrift() throws {
        let h = try RuleHarness(); defer { h.clean() }
        let sleep = FlintSleepRulesController(environment: h.environment)
        let schedController = FlintSchedulesController(environment: h.environment)

        // (a) Paired Night + Morning delete with partial cancel of sleep.night.
        var bothOn = try XCTUnwrap(sleep.editorSnapshot()).config
        bothOn.enabled = true
        bothOn.sleepAssist = .windDown
        bothOn.morningAssist = .fullAssist
        bothOn.nightBreakLevel = .easy
        bothOn.morningBreakLevel = .easy
        XCTAssertEqual(sleep.save(bothOn, origin: .interactive), .applied)
        XCTAssertEqual(sleep.editorSnapshot()?.rules.count, 2)

        armEditDelay(.hour1, in: h)

        var turnOffAll = try XCTUnwrap(sleep.editorSnapshot()).config
        turnOffAll.enabled = false
        guard case let .editDelayRequired(tOff, 3_600, .delete) = sleep.save(turnOffAll, origin: .interactive) else {
            return XCTFail("Expected .editDelayRequired for turning off Sleep Night+Morning")
        }
        guard case .queued = sleep.save(turnOffAll, confirmation: tOff, origin: .interactive) else {
            return XCTFail()
        }

        // Cancel ONLY sleep.night's pending delete; leave sleep.morning pending delete.
        let pendingSnap = try XCTUnwrap(sleep.editorSnapshot())
        let nightRule = try XCTUnwrap(pendingSnap.rules.first { $0.id == FlintSleepRulesController.nightID })
        let nightProt = try XCTUnwrap(nightRule.protection)
        XCTAssertEqual(schedController.cancelQueuedChange(nightRule.id, expected: nightProt), .applied)

        // Advance past 1h and commit matured deletes on host: sleep.morning deletes, sleep.night stays enabled,
        // and flint.sleepConfig reconciles cleanly (`enabled == true`, `morningAssist == .off`, `matchesSleep == true`).
        h.advance(3_605)
        XCTAssertTrue(schedController.commitPendingEditDelays())
        let afterPartial = try XCTUnwrap(sleep.editorSnapshot(), "Partial cancel must NOT brick Sleep/schedules")
        XCTAssertTrue(afterPartial.config.enabled)
        XCTAssertEqual(afterPartial.config.sleepAssist, .windDown)
        XCTAssertEqual(afterPartial.config.morningAssist, .off)
        XCTAssertEqual(afterPartial.rules.map(\.id), [FlintSleepRulesController.nightID])
        XCTAssertTrue(FlintDesiredRules.matchesSleep(afterPartial.config, rules: afterPartial.rules))
        XCTAssertNotNil(FlintDesiredRules.load(FlintScheduleRule.self, key: .schedules, from: h.defaults,
                                               at: h.now, recoveryDirectory: h.environment.recoveryDirectory))

        // (b) Sleep `.edit` weakening keeps flint.sleepConfig unchanged while pending and after cancel,
        //     then updates atomically on maturity.
        var weakenNight = afterPartial.config
        weakenNight.schedule = FlintSchedule(startHour: 23, startMinute: 0, endHour: 6, endMinute: 0)
        guard case let .editDelayRequired(tEdit, 3_600, .edit) = sleep.save(weakenNight, origin: .interactive) else {
            return XCTFail("Expected .editDelayRequired for weakening Sleep schedule")
        }
        let editReceipt = sleep.saveWithReceipt(weakenNight, confirmation: tEdit, origin: .interactive)
        guard case .queued = editReceipt.result else {
            return XCTFail("Expected .queued for Sleep edit, got \(editReceipt.result)")
        }
        let duringEditWait = try XCTUnwrap(sleep.editorSnapshot())
        XCTAssertEqual(duringEditWait.config.schedule.startHour, 22, "flint.sleepConfig must NOT drift while Sleep edit is pending")
        XCTAssertEqual(duringEditWait.config.schedule.endHour, 7)

        // Cancel pending edit -> config still untouched at 22:00-07:00.
        let pendingNight = try XCTUnwrap(duringEditWait.rules.first { $0.id == FlintSleepRulesController.nightID })
        XCTAssertEqual(schedController.cancelQueuedChange(pendingNight.id, expected: try XCTUnwrap(pendingNight.protection)), .applied)
        let afterEditCancel = try XCTUnwrap(sleep.editorSnapshot())
        XCTAssertEqual(afterEditCancel.config.schedule.startHour, 22)
        XCTAssertEqual(afterEditCancel.config.schedule.endHour, 7)

        // Re-queue weakening edit and let it mature -> both rule and flint.sleepConfig update atomically!
        var weakenAgain = afterEditCancel.config
        weakenAgain.schedule = FlintSchedule(startHour: 23, startMinute: 0, endHour: 6, endMinute: 0)
        guard case let .editDelayRequired(tEdit2, 3_600, .edit) = sleep.save(weakenAgain, origin: .interactive) else {
            return XCTFail()
        }
        guard case .queued = sleep.save(weakenAgain, confirmation: tEdit2, origin: .interactive) else {
            return XCTFail()
        }
        h.advance(3_605)
        XCTAssertTrue(schedController.commitPendingEditDelays())
        let afterEditMaturity = try XCTUnwrap(sleep.editorSnapshot())
        XCTAssertEqual(afterEditMaturity.config.schedule.startHour, 23)
        XCTAssertEqual(afterEditMaturity.config.schedule.endHour, 6)
        XCTAssertEqual(afterEditMaturity.rules.first?.schedule.startHour, 23)
        XCTAssertTrue(FlintDesiredRules.matchesSleep(afterEditMaturity.config, rules: afterEditMaturity.rules))
    }

    func testBlocker5_DefaultReloadAndEmergencyPassResumeNeverCommitMaturedDeletes() throws {
        let h = try RuleHarness(); defer { h.clean() }
        let schedule = h.install(inactiveSchedule(id: "bg-sched", name: "BG Sched", tier: .easy))
        let limit = h.install(FlintLimitRule(
            id: "bg-limit", name: "BG Limit", thresholdMinutes: 30,
            breakLevel: .easy, enabled: false, protection: .init(timeZoneID: "UTC")
        ))
        let openLimit = h.install(FlintOpenLimitRule(
            id: "bg-open", name: "BG Open", opensAllowed: 3,
            breakLevel: .easy, enabled: false, protection: .init(timeZoneID: "UTC")
        ))
        armEditDelay(.minutes15, in: h)
        let arbiter = FlintRuleArbiter(environment: h.environment)

        // Queue .delete on all 3 domains.
        guard case let .editDelayRequired(ts, _, .delete) = arbiter.delete(
            FlintScheduleRule.self, id: schedule.id, revision: schedule.revision, confirmation: nil, origin: .interactive
        ), case .queued = arbiter.delete(
            FlintScheduleRule.self, id: schedule.id, revision: schedule.revision, confirmation: ts, origin: .interactive
        ) else { return XCTFail() }
        guard case let .editDelayRequired(tl, _, .delete) = arbiter.delete(
            FlintLimitRule.self, id: limit.id, revision: limit.revision, confirmation: nil, origin: .interactive
        ), case .queued = arbiter.delete(
            FlintLimitRule.self, id: limit.id, revision: limit.revision, confirmation: tl, origin: .interactive
        ) else { return XCTFail() }
        guard case let .editDelayRequired(to, _, .delete) = arbiter.delete(
            FlintOpenLimitRule.self, id: openLimit.id, revision: openLimit.revision, confirmation: nil, origin: .interactive
        ), case .queued = arbiter.delete(
            FlintOpenLimitRule.self, id: openLimit.id, revision: openLimit.revision, confirmation: to, origin: .interactive
        ) else { return XCTFail() }

        h.advance(15 * 60 + 5)

        // Default reload() (used by background paths and FlintEmergencyPassRuleEffects.resume) MUST NOT delete!
        _ = FlintSchedulesController(environment: h.environment).reload()
        FlintLimitsController(environment: h.environment).reload()
        FlintOpenLimitsController(environment: h.environment).reload(reapplyShields: false)

        XCTAssertEqual(h.load(FlintScheduleRule.self).first?.protection?.pendingEditDelay?.status, .readyForHostDelete)
        XCTAssertEqual(h.load(FlintLimitRule.self).first?.protection?.pendingEditDelay?.status, .readyForHostDelete)
        XCTAssertEqual(h.load(FlintOpenLimitRule.self).first?.protection?.pendingEditDelay?.status, .readyForHostDelete)

        // Also prove FlintEmergencyPassRuleEffects.resume does NOT delete matured rules.
        try FlintEmergencyPassRuleEffects.resume(
            state: h.ledger.read().get(),
            at: FlintLedgerInstant(clock: h.clock),
            environment: h.environment,
            existingWebStores: { false }
        )
        XCTAssertEqual(h.load(FlintScheduleRule.self).count, 1, "Emergency Pass resume must NOT delete matured schedules")
        XCTAssertEqual(h.load(FlintLimitRule.self).count, 1, "Emergency Pass resume must NOT delete matured limits")
        XCTAssertEqual(h.load(FlintOpenLimitRule.self).count, 1, "Emergency Pass resume must NOT delete matured open limits")

        // Explicit host reload(allowHostDeletes: true) commits matured deletes cleanly.
        _ = FlintSchedulesController(environment: h.environment).reload(allowHostDeletes: true)
        FlintLimitsController(environment: h.environment).reload(allowHostDeletes: true)
        FlintOpenLimitsController(environment: h.environment).reload(reapplyShields: false, allowHostDeletes: true)
        XCTAssertTrue(h.load(FlintScheduleRule.self).isEmpty)
        XCTAssertTrue(h.load(FlintLimitRule.self).isEmpty)
        XCTAssertTrue(h.load(FlintOpenLimitRule.self).isEmpty)
    }

    func testBlocker8_CommitMaturedHostDeletesReconcilesOutsideRuleStoreLock() throws {
        let h = try RuleHarness(); defer { h.clean() }
        XCTAssertTrue(FlintRuleStoreLock.prepareInitialization(environment: h.environment))
        armEditDelay(.minutes15, in: h)
        var specs: [String: FlintUsageCooldownRegistration.MonitorSpec] = [:]
        var reconcileCalledWhileLockFree = false
        var reconcileCount = 0
        let env = FlintUsageEngineEnvironment(
            ledger: { h.ledger },
            clock: h.clock,
            rulesEnvironment: h.environment,
            wait: { h.advance($0) },
            isAuthorizedForSetup: { true },
            isAuthorizedForEnforcement: { true },
            registeredActivities: { Set(specs.keys) },
            hasMonitorEvent: { activity, event in specs[activity]?.eventMinutes[event] != nil },
            ensureMonitor: { spec, _ in specs[spec.name] = spec; return true },
            stopMonitors: { names in for n in names { specs.removeValue(forKey: n) } },
            applyShield: { _, _ in
                reconcileCount += 1
                // FlintRuleStoreLock.currentEnvironment is nil ONLY after the lock was released!
                if FlintRuleStoreLock.currentEnvironment == nil {
                    reconcileCalledWhileLockFree = true
                }
                return true
            },
            publishStatus: {},
            recordHealth: { _, _ in }
        )
        let controller = FlintUsageCooldownController(environment: env)
        let cd = try controller.addRule(name: "LockCheck", selection: try makeSelection("app.lc"), usageMinutes: 10, cooldownMinutes: 5).get()
        _ = try controller.deleteRule(id: cd.id, origin: .interactive, confirmed: true).get()
        reconcileCount = 0
        h.advance(15 * 60 + 5)

        XCTAssertTrue(controller.commitMaturedHostDeletes(reconcileAfterDelete: true))
        XCTAssertTrue(controller.rules().isEmpty)
        XCTAssertTrue(reconcileCalledWhileLockFree, "reconcile() must run AFTER releasing FlintRuleStoreLock")
        XCTAssertGreaterThan(reconcileCount, 0)

        // Verify reconcileAfterDelete: false skips reconcile (avoids double reconcile in FlintProtectionLiveLayers).
        let cd2 = try controller.addRule(name: "NoDouble", selection: try makeSelection("app.nd2"), usageMinutes: 10, cooldownMinutes: 5).get()
        _ = try controller.deleteRule(id: cd2.id, origin: .interactive, confirmed: true).get()
        reconcileCount = 0
        h.advance(15 * 60 + 5)
        XCTAssertTrue(controller.commitMaturedHostDeletes(reconcileAfterDelete: false))
        XCTAssertTrue(controller.rules().isEmpty)
        XCTAssertEqual(reconcileCount, 0)
    }

    func testBlocker9_QueueRemovalDuringActiveCooldownResetsToCountingDownAfterCooldownEnds() throws {
        let h = try RuleHarness(); defer { h.clean() }
        let (cooldowns, _, _) = makeCooldownHarness(h)
        let rule = try cooldowns.addRule(name: "Video", selection: try makeSelection("app.vid"), usageMinutes: 10, cooldownMinutes: 1).get()
        cooldowns.reconcile(reconcileRemovalGuard: false)
        let fresh = try XCTUnwrap(cooldowns.rules().first { $0.id == rule.id })

        // Trigger active 1-minute cooldown.
        h.advance(10 * 60 + 5)
        cooldowns.reconcile(activity: fresh.meterActivity, event: fresh.thresholdEvent, reconcileRemovalGuard: false)
        let cooling = try XCTUnwrap(cooldowns.rules().first { $0.id == rule.id })
        XCTAssertTrue(cooling.cooling)

        // Arm 6-hour Edit Delay and call queueRemovalAfterCooldown during the active 1m cooldown.
        armEditDelay(.hours6, in: h)
        let queued = try cooldowns.queueRemovalAfterCooldown(id: rule.id, origin: .interactive, confirmed: true).get()
        XCTAssertEqual(queued.pendingEditDelay?.status, .countingDown,
                       "Pending 6h Edit Delay queued during a 1m cooldown must initialize as .countingDown")

        // Advance 2m: 1m cooldown has ended, 5h 58m of Edit Delay remains -> status MUST be .countingDown!
        h.advance(120)
        cooldowns.reconcile(reconcileRemovalGuard: false)
        let afterCooldown = try XCTUnwrap(cooldowns.rules().first { $0.id == rule.id })
        XCTAssertFalse(afterCooldown.cooling)
        XCTAssertTrue(afterCooldown.enabled)
        XCTAssertEqual(afterCooldown.pendingEditDelay?.status, .countingDown)
    }

    func testNits1And2_MaturedActiveEditCapturesOccurrenceAndSetEnabledTrueClearsPendingDelay() throws {
        let h = try RuleHarness(); defer { h.clean() }
        armEditDelay(.hour1, in: h)
        let arbiter = FlintRuleArbiter(environment: h.environment)

        // Nit 2: Calling setEnabled(true) on a disabled rule with pendingEditDelay applies immediately & clears pendingEditDelay.
        let disabled = h.install(inactiveSchedule(id: "paused-nit2", name: "Paused", tier: .easy, enabled: false))
        guard case let .editDelayRequired(tDel, _, .delete) = arbiter.delete(
            FlintScheduleRule.self, id: disabled.id, revision: disabled.revision, confirmation: nil, origin: .interactive
        ), case .queued = arbiter.delete(
            FlintScheduleRule.self, id: disabled.id, revision: disabled.revision, confirmation: tDel, origin: .interactive
        ) else { return XCTFail() }
        let withPending = try XCTUnwrap(h.load(FlintScheduleRule.self).first { $0.id == disabled.id })
        XCTAssertNotNil(withPending.protection?.pendingEditDelay)
        XCTAssertEqual(
            arbiter.setEnabled(FlintScheduleRule.self, id: withPending.id, enabled: true,
                               revision: withPending.revision, confirmation: nil, origin: .interactive),
            .applied,
            "Enabling a disabled rule with pendingEditDelay must succeed immediately"
        )
        let reenabled = try XCTUnwrap(h.load(FlintScheduleRule.self).first { $0.id == disabled.id })
        XCTAssertTrue(reenabled.enabled)
        XCTAssertNil(reenabled.protection?.pendingEditDelay, "Enabling a disabled rule must clear pendingEditDelay")

        // Nit 1: Matured .edit whose NEW schedule window is currently active captures occurrence + guards.
        let inactive = h.install(inactiveSchedule(id: "nit1-sched", name: "Shifting", startHour: 21, endHour: 22, tier: .hardcore))
        var edited = inactive
        // Currently 12:00 UTC; new window 12:30-14:00 UTC is a weakening (different window) and will be ACTIVE at 13:01 UTC!
        edited.schedule = FlintSchedule(startHour: 12, startMinute: 30, endHour: 14, endMinute: 0)
        guard case let .editDelayRequired(tEdit, _, .edit) = arbiter.upsert(edited, confirmation: nil, origin: .interactive),
              case .queued = arbiter.upsert(edited, confirmation: tEdit, origin: .interactive) else {
            return XCTFail("Expected Edit Delay for shifting inactive schedule window")
        }
        h.advance(3_660) // 13:01 UTC: old 21:00-22:00 is still inactive, new 12:30-14:00 is ACTIVE!
        XCTAssertTrue(arbiter.applyQueued(FlintScheduleRule.self, allowHostDeletes: true))
        let matured = try XCTUnwrap(h.load(FlintScheduleRule.self).first { $0.id == inactive.id })
        XCTAssertNil(matured.protection?.pendingEditDelay)
        XCTAssertNotNil(matured.protection?.occurrence, "Matured .edit whose new window is active must capture nextOccurrence")
    }

    func testPROBE5C_SleepNightOnlyWeakenNightAndCreateMorningInOneSave() throws {
        let h = try RuleHarness(); defer { h.clean() }
        let sleep = FlintSleepRulesController(environment: h.environment)
        let schedController = FlintSchedulesController(environment: h.environment)

        // Initial state: Night-only (22:00-07:00), Morning off.
        var nightOnly = try XCTUnwrap(sleep.editorSnapshot()).config
        nightOnly.enabled = true
        nightOnly.sleepAssist = .windDown
        nightOnly.morningAssist = .off
        nightOnly.schedule = FlintSchedule(startHour: 22, startMinute: 0, endHour: 7, endMinute: 0)
        nightOnly.nightBreakLevel = .easy
        XCTAssertEqual(sleep.save(nightOnly, origin: .interactive), .applied)
        let baseline = try XCTUnwrap(sleep.editorSnapshot())
        XCTAssertEqual(baseline.rules.map(\.id), [FlintSleepRulesController.nightID])
        let baselineRevision = try XCTUnwrap(baseline.config.revision)

        armEditDelay(.hour1, in: h)

        // Single save: weaken Night (22:00 -> 23:00) AND create Morning (fullAssist, 45m).
        var draft = baseline.config
        draft.schedule = FlintSchedule(startHour: 23, startMinute: 0, endHour: 7, endMinute: 0)
        draft.morningAssist = .fullAssist
        draft.morningAssistMinutes = 45
        draft.morningBreakLevel = .harder

        guard case let .editDelayRequired(ticket, 3_600, .edit) = sleep.save(draft, origin: .interactive) else {
            return XCTFail("Expected .editDelayRequired for Night-only weaken Night + create Morning")
        }
        let receipt = sleep.saveWithReceipt(draft, confirmation: ticket, origin: .interactive)
        guard case .queued = receipt.result else {
            return XCTFail("Expected .queued after confirmation, got \(receipt.result)")
        }
        let verifiedConfig = try XCTUnwrap(receipt.config)
        XCTAssertEqual(verifiedConfig.revision, baselineRevision + 1)
        XCTAssertEqual(verifiedConfig.morningAssist, .fullAssist)
        XCTAssertEqual(verifiedConfig.morningAssistMinutes, 45)
        XCTAssertEqual(verifiedConfig.schedule.startHour, 22, "Weakened Night draft must not leak into flint.sleepConfig while pending")

        let duringWait = try XCTUnwrap(sleep.editorSnapshot())
        XCTAssertTrue(FlintDesiredRules.matchesSleep(duringWait.config, rules: duringWait.rules))
        let nightDuring = try XCTUnwrap(duringWait.rules.first { $0.id == FlintSleepRulesController.nightID })
        let morningDuring = try XCTUnwrap(duringWait.rules.first { $0.id == FlintSleepRulesController.morningID })
        XCTAssertTrue(morningDuring.enabled)
        XCTAssertNil(morningDuring.protection?.pendingEditDelay, "Newly created Morning window must apply immediately")
        XCTAssertEqual(nightDuring.schedule.startHour, 22)
        XCTAssertEqual(nightDuring.protection?.pendingEditDelay?.action, .edit)

        // Cancel Night's pending edit -> Morning stays enabled, Night stays at 22:00-07:00, snapshot stays healthy.
        XCTAssertEqual(
            schedController.cancelQueuedChange(nightDuring.id, expected: try XCTUnwrap(nightDuring.protection)),
            .applied
        )
        let afterCancel = try XCTUnwrap(sleep.editorSnapshot())
        XCTAssertTrue(FlintDesiredRules.matchesSleep(afterCancel.config, rules: afterCancel.rules))
        XCTAssertEqual(afterCancel.config.schedule.startHour, 22)
        XCTAssertEqual(afterCancel.config.morningAssist, .fullAssist)
        XCTAssertEqual(Set(afterCancel.rules.map(\.id)), Set([FlintSleepRulesController.nightID, FlintSleepRulesController.morningID]))

        // Also verify full maturity path on a fresh Night-only harness.
        let h2 = try RuleHarness(); defer { h2.clean() }
        let sleep2 = FlintSleepRulesController(environment: h2.environment)
        let sched2 = FlintSchedulesController(environment: h2.environment)
        var n2 = try XCTUnwrap(sleep2.editorSnapshot()).config
        n2.enabled = true
        n2.sleepAssist = .windDown
        n2.morningAssist = .off
        n2.schedule = FlintSchedule(startHour: 22, startMinute: 0, endHour: 7, endMinute: 0)
        n2.nightBreakLevel = .easy
        XCTAssertEqual(sleep2.save(n2, origin: .interactive), .applied)
        armEditDelay(.hour1, in: h2)
        var d2 = try XCTUnwrap(sleep2.editorSnapshot()).config
        d2.schedule = FlintSchedule(startHour: 23, startMinute: 0, endHour: 7, endMinute: 0)
        d2.morningAssist = .fullAssist
        guard case let .editDelayRequired(t2, 3_600, .edit) = sleep2.save(d2, origin: .interactive),
              case .queued = sleep2.save(d2, confirmation: t2, origin: .interactive) else {
            return XCTFail("Expected .editDelayRequired then .queued for PROBE5C maturity path")
        }
        h2.advance(3_605)
        XCTAssertTrue(sched2.commitPendingEditDelays())
        let afterMaturity = try XCTUnwrap(sleep2.editorSnapshot())
        XCTAssertTrue(FlintDesiredRules.matchesSleep(afterMaturity.config, rules: afterMaturity.rules))
        XCTAssertEqual(afterMaturity.config.schedule.startHour, 23)
        XCTAssertEqual(afterMaturity.config.morningAssist, .fullAssist)
        XCTAssertEqual(afterMaturity.rules.first { $0.id == FlintSleepRulesController.nightID }?.schedule.startHour, 23)
        XCTAssertNil(afterMaturity.rules.first { $0.id == FlintSleepRulesController.nightID }?.protection?.pendingEditDelay)
    }

    func testPROBE5D_SleepMorningOnlyCreateNightAndDeleteMorningInOneSave() throws {
        let h = try RuleHarness(); defer { h.clean() }
        let sleep = FlintSleepRulesController(environment: h.environment)
        let schedController = FlintSchedulesController(environment: h.environment)

        // Initial state: Morning-only (sleepAssist == .off, morningAssist == .fullAssist).
        var morningOnly = try XCTUnwrap(sleep.editorSnapshot()).config
        morningOnly.enabled = true
        morningOnly.sleepAssist = .off
        morningOnly.morningAssist = .fullAssist
        morningOnly.schedule = FlintSchedule(startHour: 22, startMinute: 0, endHour: 7, endMinute: 0)
        morningOnly.morningBreakLevel = .easy
        XCTAssertEqual(sleep.save(morningOnly, origin: .interactive), .applied)
        let baseline = try XCTUnwrap(sleep.editorSnapshot())
        XCTAssertEqual(baseline.rules.map(\.id), [FlintSleepRulesController.morningID])
        let baselineRevision = try XCTUnwrap(baseline.config.revision)

        armEditDelay(.hour1, in: h)

        // Single save: create Night (windDown) AND delete Morning (morningAssist = .off).
        var draft = baseline.config
        draft.sleepAssist = .windDown
        draft.nightBreakLevel = .harder
        draft.morningAssist = .off

        guard case let .editDelayRequired(ticket, 3_600, .delete) = sleep.save(draft, origin: .interactive) else {
            return XCTFail("Expected .editDelayRequired for Morning-only create Night + delete Morning")
        }
        let receipt = sleep.saveWithReceipt(draft, confirmation: ticket, origin: .interactive)
        guard case .queued = receipt.result else {
            return XCTFail("Expected .queued after confirmation, got \(receipt.result)")
        }
        let verifiedConfig = try XCTUnwrap(receipt.config)
        XCTAssertEqual(verifiedConfig.revision, baselineRevision + 1)
        XCTAssertEqual(verifiedConfig.sleepAssist, .windDown)
        XCTAssertEqual(verifiedConfig.morningAssist, .fullAssist, "Pending Morning delete must keep morningAssist active until maturity")

        let duringWait = try XCTUnwrap(sleep.editorSnapshot())
        XCTAssertTrue(FlintDesiredRules.matchesSleep(duringWait.config, rules: duringWait.rules))
        let nightDuring = try XCTUnwrap(duringWait.rules.first { $0.id == FlintSleepRulesController.nightID })
        let morningDuring = try XCTUnwrap(duringWait.rules.first { $0.id == FlintSleepRulesController.morningID })
        XCTAssertTrue(nightDuring.enabled)
        XCTAssertNil(nightDuring.protection?.pendingEditDelay, "Newly created Night window must apply immediately")
        XCTAssertTrue(morningDuring.enabled)
        XCTAssertEqual(morningDuring.protection?.pendingEditDelay?.action, .delete)

        // Advance past 1h and commit host delete -> Morning deletes cleanly, Night remains enabled.
        h.advance(3_605)
        XCTAssertTrue(schedController.commitPendingEditDelays())
        let afterDelete = try XCTUnwrap(sleep.editorSnapshot())
        XCTAssertTrue(FlintDesiredRules.matchesSleep(afterDelete.config, rules: afterDelete.rules))
        XCTAssertTrue(afterDelete.config.enabled)
        XCTAssertEqual(afterDelete.config.sleepAssist, .windDown)
        XCTAssertEqual(afterDelete.config.morningAssist, .off)
        XCTAssertEqual(afterDelete.rules.map(\.id), [FlintSleepRulesController.nightID])
    }

    // MARK: - Recovery & Anti-Bypass Hardening Batch 1 (F3, F4, F5, F10)

    func testF3_EmergencyPassDisableClearsPendingEditDelayAndArbiterRejectsStaleBaseRevision() throws {
        // (a) Emergency Pass `applyCommittedDisable` clears `pendingEditDelay` on affected schedules,
        //     limits, and open limits — including already-disabled rules still carrying `pendingEditDelay`.
        let h = try RuleHarness(); defer { h.clean() }
        let activeWindow = FlintRuleWindow(start: h.now.addingTimeInterval(-300), end: h.now.addingTimeInterval(3_600))
        let anchor = FlintEditDelayAnchor(duration: 3_600, instant: FlintLedgerInstant(clock: h.clock))

        var activeSched = FlintScheduleRule(
            id: "pass-sched",
            name: "Pass Sched",
            schedule: .init(startHour: 8, endHour: 18),
            breakLevel: .hardcore,
            allowListMode: false,
            enabled: true,
            protection: .init(timeZoneID: "UTC"),
            oneShot: activeWindow
        )
        var activeSchedNext = activeSched
        activeSchedNext.protection?.revision = 2
        activeSchedNext.protection?.activityRevision = 2
        activeSched.protection?.pendingEditDelay = FlintPendingEditDelay(
            action: .edit,
            baseRevision: 1,
            snapshot: try JSONEncoder().encode(activeSchedNext),
            fingerprint: try activeSchedNext.fingerprint(action: FlintQueuedRuleChange.Action.edit.rawValue),
            anchor: anchor
        )

        var disabledWithPending = FlintScheduleRule(
            id: "disabled-pending",
            name: "Disabled Pending",
            schedule: .init(startHour: 20, endHour: 21),
            breakLevel: .easy,
            allowListMode: false,
            enabled: false,
            protection: .init(timeZoneID: "UTC")
        )
        disabledWithPending.protection?.pendingEditDelay = FlintPendingEditDelay(
            action: .delete,
            baseRevision: 1,
            snapshot: nil,
            fingerprint: "delete:\(disabledWithPending.id)",
            anchor: anchor
        )

        var activeLimit = FlintLimitRule(
            id: "pass-limit",
            name: "Pass Limit",
            thresholdMinutes: 30,
            breakLevel: .hardcore,
            enabled: true,
            protection: .init(timeZoneID: "UTC")
        )
        activeLimit.protection?.pendingEditDelay = FlintPendingEditDelay(
            action: .delete,
            baseRevision: 1,
            snapshot: nil,
            fingerprint: "delete:\(activeLimit.id)",
            anchor: anchor
        )

        var activeOpen = FlintOpenLimitRule(
            id: "pass-open",
            name: "Pass Open",
            opensAllowed: 3,
            breakLevel: .hardcore,
            enabled: true,
            protection: .init(timeZoneID: "UTC")
        )
        activeOpen.protection?.pendingEditDelay = FlintPendingEditDelay(
            action: .delete,
            baseRevision: 1,
            snapshot: nil,
            fingerprint: "delete:\(activeOpen.id)",
            anchor: anchor
        )

        _ = installMany([activeSched, disabledWithPending], in: h)
        _ = installMany([activeLimit], in: h)
        _ = installMany([activeOpen], in: h)

        // Obtain a real sealed disable authorization covering all 4 rules (including the disabled rule
        // with pendingEditDelay via a synthetic scope commitment).
        enum Capture: Error { case pending }
        var capturedAuth: FlintPassDisableAuthorization?
        let disabledCommitment = FlintPassCommitment(
            id: "schedule:\(disabledWithPending.id)",
            name: disabledWithPending.name,
            kind: .schedule,
            naturalStart: h.now.addingTimeInterval(-300),
            naturalEnd: h.now.addingTimeInterval(3_600),
            storeName: disabledWithPending.storeName,
            activityName: disabledWithPending.activityName,
            wasEnforcing: false,
            tier: .easy
        )
        let passController = FlintEmergencyPassController(environment: .init(
            ledger: { h.ledger },
            clock: h.clock,
            scope: { state, now in
                var base = try FlintEmergencyPassScope.load(
                    state: state, at: now, defaults: h.defaults,
                    calendar: h.clock.calendar(), hasThresholdShield: { _ in false }
                )
                if !base.rules.contains(where: { $0.id == disabledCommitment.id }) {
                    base = FlintPassScope(
                        revision: base.revision,
                        sessions: base.sessions,
                        rules: base.rules + [disabledCommitment],
                        stores: base.stores
                    )
                }
                return base
            },
            registerCarrier: { _, _, _ in },
            terminate: { _, _ in },
            release: { _ in },
            resume: { _, _ in },
            disable: { capturedAuth = $0; throw Capture.pending },
            emit: { _ in }
        ))
        let preview = try passController.preview().get()
        _ = try passController.use(previewRevision: preview.revision, operationID: "op-f3-pass").get()
        let currentScope = try passController.currentScope().get()
        XCTAssertEqual(
            passController.disableCommitments(
                previewRevision: currentScope.revision,
                ruleIDs: Set(currentScope.rules.map(\.id))
            ),
            .failure(.applying)
        )
        let authorization = try XCTUnwrap(capturedAuth)
        try FlintEmergencyPassRuleEffects.applyCommittedDisable(authorization, ledger: h.ledger, defaults: h.defaults)

        let postPassSchedules = h.load(FlintScheduleRule.self)
        let disabledActive = try XCTUnwrap(postPassSchedules.first { $0.id == activeSched.id })
        let disabledPreExisting = try XCTUnwrap(postPassSchedules.first { $0.id == disabledWithPending.id })
        let disabledLimit = try XCTUnwrap(h.load(FlintLimitRule.self).first { $0.id == activeLimit.id })
        let disabledOpen = try XCTUnwrap(h.load(FlintOpenLimitRule.self).first { $0.id == activeOpen.id })

        XCTAssertFalse(disabledActive.enabled)
        XCTAssertNil(disabledActive.protection?.pendingEditDelay, "Pass disable must clear pendingEditDelay on schedule")
        XCTAssertEqual(disabledActive.protection?.revision, 2)

        XCTAssertFalse(disabledPreExisting.enabled)
        XCTAssertNil(disabledPreExisting.protection?.pendingEditDelay, "Pass disable must clear pendingEditDelay on already-disabled rule")
        XCTAssertEqual(disabledPreExisting.protection?.revision, 2)

        XCTAssertFalse(disabledLimit.enabled)
        XCTAssertNil(disabledLimit.protection?.pendingEditDelay, "Pass disable must clear pendingEditDelay on time limit")

        XCTAssertFalse(disabledOpen.enabled)
        XCTAssertNil(disabledOpen.protection?.pendingEditDelay, "Pass disable must clear pendingEditDelay on open limit")

        // Replay must remain idempotent (no further revision bump).
        try FlintEmergencyPassRuleEffects.applyCommittedDisable(authorization, ledger: h.ledger, defaults: h.defaults)
        XCTAssertEqual(h.load(FlintScheduleRule.self).first { $0.id == activeSched.id }?.protection?.revision, 2)
        XCTAssertEqual(h.load(FlintScheduleRule.self).first { $0.id == disabledWithPending.id }?.protection?.revision, 2)

        // (b) `FlintRuleArbiter.reconcilePendingEditDelays` enforces `pending.baseRevision == rule.revision`
        //     and clears stale pre-pass Edit Delays instead of re-enabling or deleting superseded rules.
        let h2 = try RuleHarness(); defer { h2.clean() }
        let installed = installMany([
            inactiveSchedule(id: "stale-edit", name: "Stale Edit", startHour: 21, endHour: 22, tier: .hardcore),
            inactiveSchedule(id: "stale-delete", name: "Stale Delete", startHour: 19, endHour: 20, tier: .easy)
        ], in: h2)
        armEditDelay(.hour1, in: h2)
        let arbiter = FlintRuleArbiter(environment: h2.environment)

        var shortened = installed[0]
        shortened.schedule = FlintSchedule(startHour: 21, startMinute: 30, endHour: 22, endMinute: 0)
        guard case let .editDelayRequired(tEdit, _, .edit) = arbiter.upsert(shortened, confirmation: nil, origin: .interactive),
              case .queued = arbiter.upsert(shortened, confirmation: tEdit, origin: .interactive) else {
            return XCTFail("Expected queued .edit")
        }
        guard case let .editDelayRequired(tDel, _, .delete) = arbiter.delete(
            FlintScheduleRule.self, id: installed[1].id, revision: installed[1].revision, confirmation: nil, origin: .interactive
        ), case .queued = arbiter.delete(
            FlintScheduleRule.self, id: installed[1].id, revision: installed[1].revision, confirmation: tDel, origin: .interactive
        ) else {
            return XCTFail("Expected queued .delete")
        }

        // Simulate a superseded revision bump (as if a pre-fix Emergency Pass disabled both rules without clearing pendingEditDelay).
        var tampered = h2.load(FlintScheduleRule.self)
        for idx in tampered.indices {
            tampered[idx].enabled = false
            let nextRev = (tampered[idx].protection?.revision ?? 0) + 1
            tampered[idx].protection?.revision = nextRev
            tampered[idx].protection?.activityRevision = nextRev
        }
        XCTAssertTrue(FlintDesiredRules.save(tampered, key: .schedules, to: h2.defaults))

        // Mature past 1h and reconcile: neither stale edit nor stale delete may apply, and both must clear!
        h2.advance(3_660)
        XCTAssertTrue(arbiter.applyQueued(FlintScheduleRule.self, allowHostDeletes: true))

        let reconciled = h2.load(FlintScheduleRule.self)
        XCTAssertEqual(reconciled.count, 2, "Stale .delete must NOT delete a rule whose revision advanced")
        let afterEdit = try XCTUnwrap(reconciled.first { $0.id == "stale-edit" })
        let afterDelete = try XCTUnwrap(reconciled.first { $0.id == "stale-delete" })
        XCTAssertFalse(afterEdit.enabled, "Stale .edit snapshot must NOT re-enable a pass-disabled rule")
        XCTAssertEqual(afterEdit.schedule.startMinute, 0)
        XCTAssertNil(afterEdit.protection?.pendingEditDelay, "Stale .edit pendingEditDelay must be cleared")
        XCTAssertFalse(afterDelete.enabled)
        XCTAssertNil(afterDelete.protection?.pendingEditDelay, "Stale .delete pendingEditDelay must be cleared")
    }

    func testF4_CooldownReconcileBlocksMaturedEditDelayUnderUnavailablePassGateAndRejectsMalformedSnapshot() throws {
        let h = try RuleHarness(); defer { h.clean() }
        armEditDelay(.minutes15, in: h)
        let (cooldowns, _, _) = makeCooldownHarness(h)
        let sel1 = try makeSelection("app.f4.one")
        let sel2 = try makeSelection("app.f4.two")

        let cdOff = try cooldowns.addRule(name: "OffTarget", selection: sel1, usageMinutes: 15, cooldownMinutes: 20).get()
        let cdEdit = try cooldowns.addRule(name: "EditTarget", selection: sel1, usageMinutes: 15, cooldownMinutes: 20).get()

        _ = try cooldowns.setEnabled(id: cdOff.id, enabled: false, origin: .interactive, confirmed: true).get()
        _ = try cooldowns.updateRule(
            id: cdEdit.id, name: "EditTarget Weaker", selection: sel2,
            usageMinutes: 30, cooldownMinutes: 10, origin: .interactive, confirmed: true
        ).get()

        // Advance past 15m maturity, then force pass gate to `.unavailable`.
        h.advance(16 * 60)
        _ = try h.ledger.transaction { state in
            state.pass.usage = .unknown
        }.get()
        XCTAssertEqual(FlintPassRecoveryGate.evaluate(try h.ledger.peek().get(), at: .init(clock: h.clock)), .unavailable)

        // (a) Under `.unavailable` pass gate, reconcile MUST refuse to commit matured `.turnOff` and `.edit`.
        cooldowns.reconcile(reconcileRemovalGuard: false)
        let blockedOff = try XCTUnwrap(cooldowns.rules().first { $0.id == cdOff.id })
        let blockedEdit = try XCTUnwrap(cooldowns.rules().first { $0.id == cdEdit.id })
        XCTAssertTrue(blockedOff.enabled, "Matured .turnOff must not commit while pass gate is .unavailable")
        XCTAssertNotNil(blockedOff.pendingEditDelay)
        XCTAssertEqual(blockedEdit.usageMinutes, 15, "Matured .edit must not commit while pass gate is .unavailable")
        XCTAssertEqual(blockedEdit.cooldownMinutes, 20)
        XCTAssertNotNil(blockedEdit.pendingEditDelay)

        // Once pass gate recovers to `.enforcing`, both matured delays commit cleanly.
        _ = try h.ledger.transaction { state in
            state.pass.usage = .neverUsed
        }.get()
        cooldowns.reconcile(reconcileRemovalGuard: false)
        let appliedOff = try XCTUnwrap(cooldowns.rules().first { $0.id == cdOff.id })
        let appliedEdit = try XCTUnwrap(cooldowns.rules().first { $0.id == cdEdit.id })
        XCTAssertFalse(appliedOff.enabled)
        XCTAssertNil(appliedOff.pendingEditDelay)
        XCTAssertEqual(appliedEdit.usageMinutes, 30)
        XCTAssertEqual(appliedEdit.cooldownMinutes, 10)
        XCTAssertNil(appliedEdit.pendingEditDelay)

        // (b) Malformed `FlintUsageCooldownEditSnapshot` variants must fail closed without mutating the rule
        //     or poisoning `usageCooldowns.hasValidStructure`.
        let validSelData = try JSONEncoder().encode(sel1)
        let emptySelData = try JSONEncoder().encode(FamilyActivitySelection())
        var overCapSelection = FamilyActivitySelection()
        var overCapTokens = Set<ApplicationToken>()
        for i in 0...(FlintShieldLimits.tokenCap) {
            overCapTokens.insert(try fictionalRuleToken("app.overcap.\(i)"))
        }
        overCapSelection.applicationTokens = overCapTokens
        let overCapSelData = try JSONEncoder().encode(overCapSelection)

        let badSnapshots: [(String, FlintUsageCooldownEditSnapshot)] = [
            ("usageMinutes == 0", .init(name: "Bad", selectionData: validSelData, usageMinutes: 0, cooldownMinutes: 15)),
            ("usageMinutes == 721", .init(name: "Bad", selectionData: validSelData, usageMinutes: 721, cooldownMinutes: 15)),
            ("cooldownMinutes == -5", .init(name: "Bad", selectionData: validSelData, usageMinutes: 15, cooldownMinutes: -5)),
            ("cooldownMinutes == 1441", .init(name: "Bad", selectionData: validSelData, usageMinutes: 15, cooldownMinutes: 1441)),
            ("undecodable selectionData", .init(name: "Bad", selectionData: Data([0xFF, 0x00]), usageMinutes: 15, cooldownMinutes: 15)),
            ("empty selection", .init(name: "Bad", selectionData: emptySelData, usageMinutes: 15, cooldownMinutes: 15)),
            ("over 50-token cap", .init(name: "Bad", selectionData: overCapSelData, usageMinutes: 15, cooldownMinutes: 15))
        ]

        let targetRule = try cooldowns.addRule(name: "Protected", selection: sel1, usageMinutes: 15, cooldownMinutes: 20).get()
        let originalGeneration = try XCTUnwrap(cooldowns.rules().first { $0.id == targetRule.id }).generation
        let originalSelectionData = try XCTUnwrap(cooldowns.rules().first { $0.id == targetRule.id }).selectionData

        for (label, badSnap) in badSnapshots {
            let snapBytes = try JSONEncoder().encode(badSnap)
            let maturedAnchor = FlintEditDelayAnchor(
                duration: 900,
                remainingSeconds: 0,
                instant: FlintLedgerInstant(clock: h.clock)
            )
            _ = try h.ledger.transaction { state in
                guard var cd = state.usageCooldowns,
                      let idx = cd.rules.firstIndex(where: { $0.id == targetRule.id }) else { return }
                cd.rules[idx].pendingEditDelay = FlintPendingEditDelay(
                    action: .edit,
                    baseRevision: 1,
                    snapshot: snapBytes,
                    fingerprint: "cooldown-edit:\(targetRule.id)",
                    anchor: maturedAnchor,
                    status: .countingDown
                )
                state.usageCooldowns = cd
            }.get()

            cooldowns.reconcile(reconcileRemovalGuard: false)
            let stateAfter = try h.ledger.peek().get()
            XCTAssertEqual(stateAfter.usageCooldowns?.hasValidStructure, true, "hasValidStructure poisoned by \(label)")
            let ruleAfter = try XCTUnwrap(stateAfter.usageCooldowns?.rules.first { $0.id == targetRule.id })
            XCTAssertTrue(ruleAfter.hasValidTiming, "hasValidTiming poisoned by \(label)")
            XCTAssertEqual(ruleAfter.name, "Protected", label)
            XCTAssertEqual(ruleAfter.usageMinutes, 15, label)
            XCTAssertEqual(ruleAfter.cooldownMinutes, 20, label)
            XCTAssertEqual(ruleAfter.selectionData, originalSelectionData, label)
            XCTAssertEqual(ruleAfter.generation, originalGeneration, "Invalid snapshot must not resetMeter (\(label))")
            XCTAssertNotNil(ruleAfter.pendingEditDelay, "Invalid snapshot must fail closed and retain pendingEditDelay (\(label))")
        }
    }

    func testF5_PostRebootApplyQueuedKeepsMaturedDeleteAtReadyForHostDeleteUntilCleanSameBootRead() throws {
        // 10:00 UTC: sibling-reboot (11:00-13:00) is inactive on boot-1; target is disabled and queued for 15m delete.
        let hReboot = try RuleHarness(); defer { hReboot.clean() }
        hReboot.now = ISO8601DateFormatter().date(from: "2026-10-28T10:00:00Z")!
        let rebootRules = installMany([
            inactiveSchedule(id: "sibling-reboot", name: "Sibling Reboot", startHour: 11, endHour: 13, tier: .hardcore, enabled: true),
            inactiveSchedule(id: "target-reboot", name: "Target Reboot", startHour: 21, endHour: 22, tier: .easy, enabled: false)
        ], in: hReboot)
        let targetReboot = rebootRules[1]
        armEditDelay(.minutes15, in: hReboot)
        let rebootArbiter = FlintRuleArbiter(environment: hReboot.environment)

        guard case let .editDelayRequired(ticket, 900, .delete) = rebootArbiter.delete(
            FlintScheduleRule.self, id: targetReboot.id, revision: targetReboot.revision,
            confirmation: nil, origin: .interactive
        ), case .queued = rebootArbiter.delete(
            FlintScheduleRule.self, id: targetReboot.id, revision: targetReboot.revision,
            confirmation: ticket, origin: .interactive
        ) else {
            return XCTFail("Expected queued delete for F5 test")
        }

        // Advance to 11:20 UTC on boot-1: delete delay is matured, and sibling-reboot is now active (11:00-13:00).
        hReboot.advance(80 * 60)
        // Reconcile in background to checkpoint matured delete at readyForHostDelete while still on boot-1.
        XCTAssertTrue(rebootArbiter.applyQueued(FlintScheduleRule.self, allowHostDeletes: false))
        let preRebootSibling = try XCTUnwrap(hReboot.load(FlintScheduleRule.self).first { $0.id == "sibling-reboot" })
        XCTAssertEqual(preRebootSibling.protection?.timeAnchor?.bootID, hReboot.boot)

        // Simulate reboot to boot-2 with wall clock jumped forward to 14:00 UTC (past sibling's 13:00 end!).
        hReboot.boot = "boot-f5-after-reboot"
        hReboot.monotonic = 60
        hReboot.now = ISO8601DateFormatter().date(from: "2026-10-28T14:00:00Z")!

        // FIRST post-reboot host `applyQueued(..., allowHostDeletes: true)`:
        // Raw disk `sibling-reboot.timeAnchor` still carries the prior boot ID. `observedRules` MUST NOT
        // repair the anchor and authorize deletion on this very same read!
        XCTAssertTrue(rebootArbiter.applyQueued(FlintScheduleRule.self, allowHostDeletes: true))
        let afterFirstPostReboot = hReboot.load(FlintScheduleRule.self)
        let retainedTarget = try XCTUnwrap(afterFirstPostReboot.first { $0.id == targetReboot.id },
                                           "F5: matured delete must NOT commit on the first post-reboot read")
        XCTAssertEqual(retainedTarget.protection?.pendingEditDelay?.status, .readyForHostDelete)
        let observedSibling = try XCTUnwrap(afterFirstPostReboot.first { $0.id == "sibling-reboot" })
        XCTAssertEqual(observedSibling.protection?.timeAnchor?.bootID, "boot-f5-after-reboot")

        // SUBSEQUENT clean same-boot `applyQueued(..., allowHostDeletes: true)` now sees valid current-boot
        // anchors pre-observation and commits the matured delete cleanly.
        XCTAssertTrue(rebootArbiter.applyQueued(FlintScheduleRule.self, allowHostDeletes: true))
        XCTAssertEqual(hReboot.load(FlintScheduleRule.self).map(\.id), ["sibling-reboot"])

        // Also verify corrupt/unavailable sibling timeAnchor blocks same-read delete and keeps .readyForHostDelete.
        let hCorrupt = try RuleHarness(); defer { hCorrupt.clean() }
        hCorrupt.now = ISO8601DateFormatter().date(from: "2026-10-28T10:00:00Z")!
        let corruptRules = installMany([
            inactiveSchedule(id: "corrupt-sibling", name: "Corrupt Sibling", startHour: 15, endHour: 16, tier: .hardcore, enabled: true),
            inactiveSchedule(id: "corrupt-target", name: "Corrupt Target", startHour: 21, endHour: 22, tier: .easy, enabled: false)
        ], in: hCorrupt)
        armEditDelay(.minutes15, in: hCorrupt)
        let corruptArbiter = FlintRuleArbiter(environment: hCorrupt.environment)
        guard case let .editDelayRequired(tc, 900, .delete) = corruptArbiter.delete(
            FlintScheduleRule.self, id: corruptRules[1].id, revision: corruptRules[1].revision,
            confirmation: nil, origin: .interactive
        ), case .queued = corruptArbiter.delete(
            FlintScheduleRule.self, id: corruptRules[1].id, revision: corruptRules[1].revision,
            confirmation: tc, origin: .interactive
        ) else { return XCTFail() }
        hCorrupt.advance(20 * 60)
        // Corrupt the enabled sibling's raw disk timeAnchor to `.unavailable`.
        var diskRules = hCorrupt.load(FlintScheduleRule.self)
        if let idx = diskRules.firstIndex(where: { $0.id == "corrupt-sibling" }) {
            diskRules[idx].protection?.timeAnchor = .unavailable
        }
        XCTAssertTrue(FlintDesiredRules.save(diskRules, key: .schedules, to: hCorrupt.defaults))
        XCTAssertTrue(corruptArbiter.applyQueued(FlintScheduleRule.self, allowHostDeletes: true))
        let keptTarget = try XCTUnwrap(hCorrupt.load(FlintScheduleRule.self).first { $0.id == corruptRules[1].id },
                                       "F5: unavailable sibling timeAnchor must keep matured delete at .readyForHostDelete")
        XCTAssertEqual(keptTarget.protection?.pendingEditDelay?.status, .readyForHostDelete)
    }

    func testF10_EditDelayStoreEvaluatesPassRecoveryAtomicallyInsideTransactionWithInjectedClock() throws {
        let h = try RuleHarness(); defer { h.clean() }
        // Default `recoveryGate == nil` must evaluate `FlintPassRecoveryGate.evaluate(state, at: now)`
        // inside `ledger.transaction` using `self.clock`.
        let store = FlintEditDelayStore(
            defaults: { h.defaults },
            ledger: { h.ledger },
            clock: h.clock,
            storageWritable: { true }
        )
        XCTAssertEqual(
            store.requestChange(to: .hours24, confirmed: true, origin: .interactive),
            .applied(FlintEditDelayConfig(duration: .hours24))
        )

        // Seed active Emergency Pass recovery in `h.ledger` at `h.clock`'s instant.
        let seeded = try h.ledger.transaction { state -> Bool in
            let at = FlintLedgerInstant(clock: h.clock)
            state.pass.usage = .used
            state.pass.lastOperationID = "pass-f10-unit"
            state.pass.cooldownRemaining = FlintProtectionConstants.passPeriod
            state.pass.recoveryRemaining = FlintProtectionConstants.passRecovery
            state.pass.checkpoint = at
            let session = FlintActiveSession(
                name: "Focus", startedAt: at.wall, endsAt: at.wall.addingTimeInterval(1_800),
                breakLevel: .hardcore, monitorName: "focus"
            )
            var rec = FlintPassRecovery(
                operationID: "pass-f10-unit", at: at,
                scope: FlintPassScope(revision: "r1", sessions: [session], rules: [], stores: []),
                carrierName: FlintEmergencyPassController.carrierPrefix + "pass-f10-unit"
            )
            rec.releasePending = false
            rec.eventPending = false
            state.emergencyRecovery = rec
            state.passLimitThresholds = [:]
            state.passSuppressedFocusOwners = []
            return true
        }.get()
        XCTAssertTrue(seeded)

        // While recovery is active under `h.clock`, requestChange yields Edit Delay immediately.
        XCTAssertEqual(
            store.requestChange(to: .off, confirmed: false, origin: .interactive),
            .applied(FlintEditDelayConfig(duration: .off))
        )

        // Re-arm 24h, advance `h.clock` past recovery expiry -> atomic in-transaction evaluation MUST NOT yield.
        XCTAssertEqual(
            store.requestChange(to: .hours24, confirmed: true, origin: .interactive),
            .applied(FlintEditDelayConfig(duration: .hours24))
        )
        h.advance(FlintProtectionConstants.passRecovery + 5)
        XCTAssertEqual(
            store.requestChange(to: .off, confirmed: false, origin: .interactive),
            .confirmationRequired(target: .off, current: .hours24, delaySeconds: 86_400)
        )

        // Verify optional test override receives the locked `(state, now)` evaluated inside the transaction.
        var observedStatePassOp: String?
        var observedInstant: FlintLedgerInstant?
        let overrideStore = FlintEditDelayStore(
            defaults: { h.defaults },
            ledger: { h.ledger },
            clock: h.clock,
            recoveryGate: { state, instant in
                observedStatePassOp = state.pass.lastOperationID
                observedInstant = instant
                return .unavailable
            },
            storageWritable: { true }
        )
        XCTAssertEqual(
            overrideStore.requestChange(to: .off, confirmed: false, origin: .interactive),
            .confirmationRequired(target: .off, current: .hours24, delaySeconds: 86_400),
            "`.unavailable` gate from atomic override must never yield Edit Delay"
        )
        XCTAssertEqual(observedStatePassOp, "pass-f10-unit")
        XCTAssertEqual(observedInstant, FlintLedgerInstant(clock: h.clock))
    }
}
