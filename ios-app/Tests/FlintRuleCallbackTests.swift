import XCTest
import FamilyControls
import ManagedSettings
@testable import FlintCore

final class FlintRuleCallbackTests: XCTestCase {
    func testQueueAcknowledgementDoesNotReplaceNewerIssueOrConcurrentHealth() throws {
        let h = try RuleHarness(); defer { h.clean() }
        let group = try XCTUnwrap(FlintGroupStore(suiteName: h.suite))
        group.saveArmingHealth(.init())
        group.reportScheduleCheck(queued: false)
        let first = try XCTUnwrap(group.scheduleCheckVersions())
        let other = FlintArmingHealth.Failure(activityName: "limit", reason: "Keep")
        let concurrent = group.loadArmingHealth().replacing("limits", with: .init(attempted: 1, failures: [other]))
        group.reportScheduleCheck(queued: false)
        group.reportScheduleCheck(queued: true)
        group.saveArmingHealth(concurrent)
        XCTAssertFalse(group.resolveScheduleChecks(first))
        XCTAssertEqual(group.loadArmingHealth().domains["scheduleChecks"]?.failures.count, 2)
        let latest = try XCTUnwrap(group.scheduleCheckVersions())
        h.defaults.set(Data([0]), forKey: "flint.armingHealth")
        XCTAssertTrue(h.defaults.synchronize())
        XCTAssertFalse(group.resolveScheduleChecks(latest))
        group.saveArmingHealth(concurrent)
        XCTAssertTrue(group.resolveScheduleChecks(latest))
        XCTAssertEqual(group.loadArmingHealth().failures, [other])
    }

    func testIdleQueueWarningRequiresVerifiedProtectionAndPreservesNewerFailures() throws {
        let h = try RuleHarness(); defer { h.clean() }
        let work = h.install(h.schedule(tier: .easy))
        let directory = try XCTUnwrap(FlintSleepPair.directory(h.defaults))
        let warning = FlintArmingHealth.Failure(activityName: "schedules",
            reason: "Schedule check could not be queued. Retry schedules.")
        let other = FlintArmingHealth.Failure(activityName: "schedules", reason: "Keep this failure")
        var report = FlintArmingHealth.DomainReport(attempted: 1, failures: [warning, other])
        let group = try XCTUnwrap(FlintGroupStore(suiteName: h.suite))
        group.saveArmingHealth(.init(domains: ["scheduleChecks": report]))
        var env = h.environment
        env.scheduleCheckStore = group
        env.loadHealth = group.loadArmingHealth
        var published = 0
        env.publishStatus = { published += 1 }
        func check() { _ = FlintRuleMonitor(environment: env).drainSchedules(in: directory) }
        check()
        env.verifyScheduleStore = { _, _ in false }
        check()
        XCTAssertEqual(group.loadArmingHealth().domains["scheduleChecks"]?.failures.count, 2)
        env.verifyScheduleStore = { _, _ in
            report.updatedAt.addTimeInterval(1)
            group.saveArmingHealth(.init(domains: ["scheduleChecks": report]))
            return true
        }
        check()
        XCTAssertEqual(group.loadArmingHealth().domains["scheduleChecks"]?.failures.count, 2)
        env.verifyScheduleStore = { $0.id == work.id && $1 }
        let folder = directory.appendingPathComponent("FlintScheduleChecks")
        try Data().write(to: folder)
        check()
        XCTAssertEqual(group.loadArmingHealth().domains["scheduleChecks"]?.failures.count, 2)
        XCTAssertEqual(published, 0)
        try FileManager.default.removeItem(at: folder)
        check()
        check()
        report.failures = [other]
        XCTAssertEqual(group.loadArmingHealth().domains["scheduleChecks"], report)
        XCTAssertEqual(published, 1)
        XCTAssertTrue(h.appliedSchedules.isEmpty && h.cleared.isEmpty)
    }

    func testMissingReceiptRepairsActualStoreAcrossPassAndEnd() throws {
        let h = try RuleHarness(); defer { h.clean() }
        let work = h.install(h.schedule(tier: .easy))
        let directory = try XCTUnwrap(FlintSleepPair.directory(h.defaults))
        var env = h.environment
        var suspended = true
        env.recoveryGate = { suspended ? .suspended(until: .distantFuture) : .enforcing }
        env.scheduleStoreMismatch = { _, active in
            active != (!h.appliedSchedules.isEmpty && h.cleared.isEmpty)
        }
        func access() -> Bool { FlintRuleMonitor(environment: env).drainSchedules(in: directory) }
        XCTAssertFalse(access())
        XCTAssertTrue(h.appliedSchedules.isEmpty)
        suspended = false
        XCTAssertTrue(access())
        XCTAssertTrue(access())
        XCTAssertEqual(h.appliedSchedules.map(\.id), [work.id])
        h.advance(to: try XCTUnwrap(work.protection?.occurrence?.end))
        XCTAssertTrue(access())
        XCTAssertTrue(access())
        XCTAssertEqual(h.cleared, [work.storeName])
    }

    func testMalformedReceiptCannotRetireStoreOrBlockValidSibling() throws {
        let h = try RuleHarness(); defer { h.clean() }
        let work = h.install(h.schedule(tier: .easy))
        let directory = try XCTUnwrap(FlintSleepPair.directory(h.defaults))
        let folder = directory.appendingPathComponent("FlintScheduleChecks")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let monitor = FlintRuleMonitor(environment: h.environment)
        try FlintSleepPair.access(h.defaults) {
            XCTAssertTrue(monitor.handle(.start, activity: work.activityName))
            for bad in ["bad", "flint.rule.untrusted"] {
                try Data(bad.utf8).write(to: folder.appendingPathComponent(UUID().uuidString + ".request"))
            }
        }
        XCTAssertTrue(monitor.drainSchedules(in: directory))
        XCTAssertTrue(h.cleared.isEmpty)
        XCTAssertEqual(h.appliedSchedules.map(\.id), [work.id])
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
    }

    func testSingleDeliveryInsideWriterRechecksOverlappingOwnersAfterUnlock() throws {
        for committed in [false, true] {
            let h = try RuleHarness(); defer { h.clean() }
            let work = h.install(h.schedule(tier: .easy))
            var sleep = h.schedule(tier: .easy)
            sleep.id = FlintSleepRulesController.nightID
            XCTAssertTrue(FlintDesiredRules.save([work, sleep], key: .schedules, to: h.defaults))
            let finished = expectation(description: "current schedules reconciled")
            var env = h.environment
            env.publishStatus = { finished.fulfill() }
            let monitor = FlintRuleMonitor(environment: env)
            let locked = FlintRuleStoreLock.withLock(environment: env) {
                FlintSleepPair.access(h.defaults) {
                    XCTAssertTrue(monitor.handle(.end, activity: work.activityName))
                    XCTAssertTrue(monitor.handle(.start, activity: sleep.activityName))
                    XCTAssertTrue(h.appliedSchedules.isEmpty)
                    XCTAssertTrue(h.cleared.isEmpty)
                    if committed {
                        return FlintDesiredRules.save([sleep], key: .schedules, to: h.defaults)
                    }
                    return true
                } == true
            }
            XCTAssertEqual(locked, true)
            wait(for: [finished], timeout: 4)
            XCTAssertEqual(Set(h.appliedSchedules.map(\.id)), committed ? [sleep.id] : [work.id, sleep.id])
            XCTAssertEqual(h.cleared, committed ? [work.storeName] : [])
        }
    }

    func testDelayedStartUsesTimeAfterUnlockAndClearsEndedOccurrence() throws {
        let h = try RuleHarness(); defer { h.clean() }
        let work = h.install(h.schedule(tier: .easy))
        let end = try XCTUnwrap(work.protection?.occurrence?.end)
        let finished = expectation(description: "expired owner cleared")
        var env = h.environment
        env.publishStatus = { finished.fulfill() }
        let monitor = FlintRuleMonitor(environment: env)
        _ = FlintRuleStoreLock.withLock(environment: env) {
            FlintSleepPair.access(h.defaults) {
                XCTAssertTrue(monitor.handle(.start, activity: work.activityName))
                h.advance(to: end)
            }
        }
        wait(for: [finished], timeout: 4)
        XCTAssertTrue(h.appliedSchedules.isEmpty)
        XCTAssertEqual(h.cleared, [work.storeName])
    }

    func testOldRevisionAndPrematureCurrentEndCannotClearExtendedRuleR21PC64PC66() throws {
        let h = try RuleHarness(); defer { h.clean() }
        let old = h.install(h.schedule(tier: .hardcore))
        var next = old; next.schedule.endHour = 18
        let arbiter = FlintRuleArbiter(environment: h.environment)
        guard case let .confirmationRequired(ticket, _) = arbiter.upsert(next) else { return XCTFail() }
        XCTAssertEqual(arbiter.upsert(next, confirmation: ticket), .applied)
        let saved = try XCTUnwrap(h.load(FlintScheduleRule.self).first)
        XCTAssertEqual(saved.protection?.incarnation, old.protection?.incarnation)
        XCTAssertNotEqual(saved.monitorName, old.monitorName)
        h.advance(to: old.protection!.occurrence!.end)
        let monitor = FlintRuleMonitor(environment: h.environment)
        _ = monitor.handle(.end, activity: old.monitorName)
        _ = monitor.handle(.end, activity: saved.monitorName)
        XCTAssertTrue(h.cleared.isEmpty)
        XCTAssertTrue(h.center.stops.flatMap { $0 }.contains(old.monitorName))
        h.advance(3600)
        _ = monitor.handle(.end, activity: saved.monitorName)
        XCTAssertEqual(h.cleared, [saved.storeName])
    }

    func testThresholdRequiresMatchingActivityAndEventRevisionR21PC66() throws {
        let h = try RuleHarness(); defer { h.clean() }
        let limit = h.install(FlintLimitRule(id: "limit", name: "Time", thresholdMinutes: 30,
            breakLevel: .hardcore, protection: .init(timeZoneID: "UTC")))
        let monitor = FlintRuleMonitor(environment: h.environment)
        _ = monitor.handle(.threshold(limit.eventName), activity: "flint.limit.other.r1")
        _ = monitor.handle(.threshold("flint.limitEvent.limit.r99"), activity: limit.activityName)
        _ = monitor.handle(.threshold("flint.limitEvent.limit"), activity: limit.activityName)
        XCTAssertTrue(h.appliedLimits.isEmpty)
        _ = monitor.handle(.threshold(limit.eventName), activity: limit.activityName)
        XCTAssertEqual(h.appliedLimits, [limit])
    }

    func testDuplicateDailyStartKeepsTimeBudgetAndUsesGrantAwareOpenWriterPC15PC16PC64() throws {
        let h = try RuleHarness(); defer { h.clean() }
        let time = h.install(FlintLimitRule(id: "time", name: "Time", thresholdMinutes: 10,
            protection: .init(timeZoneID: "UTC")))
        let open = h.install(FlintOpenLimitRule(id: "open", name: "Open", opensAllowed: 3,
            breakLevel: .hardcore, protection: .init(timeZoneID: "UTC")))
        let monitor = FlintRuleMonitor(environment: h.environment)
        _ = monitor.handle(.start, activity: time.activityName)
        _ = monitor.handle(.start, activity: open.activityName)
        XCTAssertTrue(h.cleared.isEmpty)
        XCTAssertEqual(h.appliedOpens, [open], "the B5 writer preserves valid bounded grants on every trigger")
        XCTAssertTrue(h.center.starts.isEmpty, "a duplicate callback must not re-register a daily budget")
        h.advance(to: time.protection!.occurrence!.end)
        _ = monitor.handle(.start, activity: time.activityName)
        _ = monitor.handle(.end, activity: time.activityName) // delayed previous-day end
        _ = monitor.handle(.start, activity: open.activityName)
        XCTAssertEqual(h.cleared, [time.storeName])
        XCTAssertEqual(h.appliedOpens.count, 2)
        XCTAssertEqual(h.appliedOpens.last?.activityName, open.activityName)
    }

    func testUnavailableDomainCallbackPreservesRegistrationAndShield() throws {
        let h = try RuleHarness(); defer { h.clean() }
        let rule = h.install(h.schedule(tier: .hardcore))
        try h.defaults.replacePairField("rules", with: nil)
        _ = FlintRuleMonitor(environment: h.environment).handle(.end, activity: rule.monitorName)
        XCTAssertTrue(h.center.stops.isEmpty); XCTAssertTrue(h.cleared.isEmpty)
        XCTAssertNotNil(h.reports["schedules"]?.failures.first)
    }

    func testModeFlipsAssignEveryOwnedFieldAndEraseStaleExceptionsR35PC11PC65() throws {
        let h = try RuleHarness(); defer { h.clean() }
        var rule = h.schedule(tier: .easy)
        let app: ApplicationToken = try fictionalRuleToken("mode-app")
        let domain: WebDomainToken = try fictionalRuleToken("mode-domain")
        let category: ActivityCategoryToken = try fictionalRuleToken("mode-category")
        rule.selection.applicationTokens = [app]
        rule.selection.webDomainTokens = [domain]
        rule.selection.categoryTokens = [category]
        let writer = RuleShieldWriter()
        // Simulate previously explicit app/domain fields, even with opaque tokens unavailable.
        writer.apps = []; writer.domains = []
        FlintRuleShield.apply(rule, to: writer) // block -> allow
        XCTAssertNil(writer.apps); XCTAssertNil(writer.domains)
        XCTAssertEqual(writer.appCategories, .all(except: [app]))
        XCTAssertEqual(writer.domainCategories, .all(except: []))
        XCTAssertTrue(FlintRuleShield.matches(rule, selection: rule.selection, store: writer))
        writer.appCategories = .all()
        XCTAssertFalse(FlintRuleShield.matches(rule, selection: rule.selection, store: writer))
        XCTAssertEqual(writer.fields, ["apps", "categories", "domains", "domainCategories"])
        writer.fields = []
        rule.allowListMode = false
        FlintRuleShield.apply(rule, to: writer) // allow -> block
        XCTAssertEqual(writer.appCategories, .specific([category])); XCTAssertNil(writer.domainCategories)
        XCTAssertEqual(writer.apps, [app]); XCTAssertEqual(writer.domains, [domain])
        XCTAssertTrue(FlintRuleShield.matches(rule, selection: rule.selection, store: writer))
        writer.domains = nil
        XCTAssertFalse(FlintRuleShield.matches(rule, selection: rule.selection, store: writer))
        var filtered = rule.selection
        filtered.webDomainTokens = []
        XCTAssertTrue(FlintRuleShield.matches(rule, selection: filtered, store: writer))
        XCTAssertFalse(FlintRuleShield.matches(rule, selection: nil, store: writer))
        XCTAssertEqual(writer.fields, ["apps", "categories", "domains", "domainCategories"])
    }

    func testBusyRepairOnlyUnionsShieldFieldsAndNeverWidensCategoryExceptions() throws {
        let h = try RuleHarness(); defer { h.clean() }
        var rule = h.schedule(tier: .hardcore); rule.allowListMode = false
        let oldApp: ApplicationToken = try fictionalRuleToken("old-app")
        let newApp: ApplicationToken = try fictionalRuleToken("new-app")
        let domain: WebDomainToken = try fictionalRuleToken("old-domain")
        let category: ActivityCategoryToken = try fictionalRuleToken("new-category")
        rule.selection.applicationTokens = [newApp]; rule.selection.categoryTokens = [category]
        let writer = RuleShieldWriter()
        writer.apps = [oldApp]; writer.domains = [domain]
        writer.appCategories = .all(except: [oldApp]); writer.domainCategories = .all()
        FlintRuleShield.add(rule, to: writer)
        XCTAssertEqual(writer.apps, [oldApp, newApp])
        XCTAssertEqual(writer.domains, [domain]); XCTAssertEqual(writer.domainCategories, .all(except: []))
        XCTAssertEqual(writer.appCategories, .all(except: []))
        XCTAssertFalse(writer.fields.contains("domains")); XCTAssertFalse(writer.fields.contains("domainCategories"))
    }

    func testNativeRuleWebChildUsesSavedZoneFrozenAndOneShotOccurrence() throws {
        let h = try RuleHarness(); defer { h.clean() }
        h.now = ISO8601DateFormatter().date(from: "2026-10-28T20:00:00Z")!
        let config = FlintWebRestrictions(enabled: false, applyDuringSchedules: true)
        for mode in ["zone", "frozen", "oneShot"] {
            var rule = h.schedule(tier: .hardcore)
            let window = FlintRuleWindow(start: h.now.addingTimeInterval(-3600), end: h.now.addingTimeInterval(3600))
            if mode == "zone" { rule.protection?.timeZoneID = "America/Los_Angeles" }
            if mode == "frozen" { rule.protection?.occurrence = window }
            if mode == "oneShot" { rule.oneShot = window }
            FlintRuleOccurrenceClock.observe(&rule, clock: h.clock)
            let children = FlintWebRestrictionChildren.isolated()
            XCTAssertTrue(children.capture([.rule(rule, window: try XCTUnwrap(rule.occurrence(at: h.now, clock: h.clock)))], global: config))
            let writer = RuleWebWriter()
            FlintRuleShield.reconcileWeb(rule, read: .available(config), writer: writer, clock: h.clock,
                owners: { [rule] }, children: children)
            XCTAssertEqual(writer.applied, [rule.storeName], mode)
            XCTAssertTrue(writer.cleared.isEmpty)
        }
    }

    func testBusyOpenAdditionsPreserveOnlyVerifiedLiveCreditsWithoutRemovingExistingFields() throws {
        let h = try RuleHarness(); defer { h.clean() }
        let granted: ApplicationToken = try fictionalRuleToken("granted")
        let blocked: ApplicationToken = try fictionalRuleToken("blocked")
        var rule = FlintOpenLimitRule(id: "open", name: "Open", opensAllowed: 3,
            protection: .init(timeZoneID: "UTC"))
        rule.selection.applicationTokens = [granted, blocked]
        let target = FlintOpenLimit.key(for: granted)
        let instant = FlintLedgerInstant(clock: h.clock)
        let snapshot = try XCTUnwrap(FlintOpenCreditRestoration.make(kind: .application,
            token: granted, storeNames: [rule.storeName]))
        let grant = FlintOpenCreditGrant(targetKey: target, operationID: "credit", grantedAt: instant,
            deadline: h.now.addingTimeInterval(300), duration: 300, coveredCauses: [rule.id],
            coveredFingerprints: [rule.id: try FlintOpenCredit.effectiveFingerprint(for: rule)],
            coveredScopes: [rule.id: try FlintOpenCredit.effectiveFingerprint(for: rule, includingCap: false)],
            coveredCaps: [rule.id: rule.opensAllowed], coveredActivities: [rule.id: rule.activityName], restoration: snapshot)
        XCTAssertTrue(grant.isValid)
        let live = FlintOpenCredit.shieldAdditions(for: rule, grants: [target: grant], at: instant, registered: { _ in true })
        XCTAssertEqual(live.selection.applicationTokens, [blocked])
        let writer = RuleShieldWriter(); writer.apps = [granted]
        FlintRuleShield.add(live, to: writer)
        XCTAssertEqual(writer.apps, [granted, blocked], "the fallback never releases an existing assertion")
        XCTAssertEqual(FlintOpenCredit.shieldAdditions(for: rule, grants: [target: grant], at: instant,
            registered: { _ in false }).selection.applicationTokens, [granted, blocked])
        h.advance(300)
        XCTAssertEqual(FlintOpenCredit.shieldAdditions(for: rule, grants: [target: grant],
            at: .init(clock: h.clock), registered: { _ in true }).selection.applicationTokens, [granted, blocked])
        rule.protection?.activityRevision += 1; rule.protection?.revision += 1
        XCTAssertEqual(FlintOpenCredit.shieldAdditions(for: rule, grants: [target: grant], at: instant,
            registered: { _ in true }).selection.applicationTokens, [granted, blocked])
    }
}

private final class RuleWebWriter: FlintWebRestrictionWriting {
    var applied: [String] = []
    var cleared: [String] = []
    func apply(_ config: FlintWebRestrictions, toStore storeName: String) { applied.append(storeName) }
    func clear(store storeName: String) { cleared.append(storeName) }
}

private final class RuleShieldWriter: FlintRuleShieldReading {
    var apps: Set<ApplicationToken>?
    var appCategories: ShieldSettings.ActivityCategoryPolicy<Application>?
    var domains: Set<WebDomainToken>?
    var domainCategories: ShieldSettings.ActivityCategoryPolicy<WebDomain>?
    var fields: [String] = []
    var currentApplications: Set<ApplicationToken>? { apps }
    var currentApplicationCategories: ShieldSettings.ActivityCategoryPolicy<Application>? { appCategories }
    var currentWebDomains: Set<WebDomainToken>? { domains }
    var currentWebDomainCategories: ShieldSettings.ActivityCategoryPolicy<WebDomain>? { domainCategories }
    func applications(_ tokens: Set<ApplicationToken>?) { fields.append("apps"); apps = tokens }
    func applicationCategories(_ policy: ShieldSettings.ActivityCategoryPolicy<Application>?) { fields.append("categories"); appCategories = policy }
    func webDomains(_ tokens: Set<WebDomainToken>?) { fields.append("domains"); domains = tokens }
    func webDomainCategories(_ policy: ShieldSettings.ActivityCategoryPolicy<WebDomain>?) { fields.append("domainCategories"); domainCategories = policy }
}
