import XCTest
import FamilyControls
@testable import FlintCore

private let openAppPayload = Data(#"["app"]"#.utf8)
private let openAppKey = FlintOpenCreditRestoration(kind: .application, encodedToken: openAppPayload, storeNames: []).targetKey

/// These tests use the real flock/atomic ledger and the production adapter ordering, with
/// fake native stores and registrar. They do not establish physical Screen Time delivery.
final class FlintOpenCreditTests: XCTestCase {
    private var directory: URL!
    private var marker: Date?
    private var now = Date(timeIntervalSince1970: 1_793_188_800) // whole-second fixture
    private var monotonic: TimeInterval = 10_000
    private var boot: String? = "boot-a"
    private var caps = ["open-a": 3]
    private var targets: Set<String> = [openAppKey]
    private var block: FlintOpenCreditBlock?
    private var contributors: [FlintOpenCreditContributor] = []
    private var fingerprintOverride: [String: String]?
    private var scopeOverride: [String: String]?
    private var activityOverride: [String: String]?
    private var transitionAvailable = true
    private var transitionHeld = false
    private let transitionLock = NSRecursiveLock()
    private var unavailableContext = false
    private var refuses = false
    private var registrations: [String: TimeInterval] = [:]
    private var released: [String] = []
    private var shielded: [String] = []
    private var order: [String] = []

    override func setUp() {
        super.setUp()
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("flint-open-\(UUID().uuidString)")
        marker = nil
        now = ISO8601DateFormatter().date(from: "2026-10-28T12:00:00Z")!
        monotonic = 10_000; boot = "boot-a"; caps = ["open-a": 3]; targets = [openAppKey]
        block = nil; unavailableContext = false; refuses = false
        contributors = []
        fingerprintOverride = nil
        scopeOverride = nil; activityOverride = nil
        transitionAvailable = true; transitionHeld = false
        registrations = [:]; released = []; shielded = []; order = []
    }
    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
        super.tearDown()
    }
    private var calendar: Calendar {
        var value = Calendar(identifier: .gregorian); value.timeZone = TimeZone(secondsFromGMT: 0)!; return value
    }
    private var clock: FlintClock {
        FlintClock(now: { self.now }, monotonic: { self.monotonic }, bootSessionID: { self.boot }, calendar: { self.calendar })
    }
    private var instant: FlintLedgerInstant { FlintLedgerInstant(clock: clock) }
    private var restoration: FlintOpenCreditRestoration {
        .init(kind: .application, encodedToken: openAppPayload, storeNames: Set(caps.keys.map { "flintO." + $0 }))
    }
    private var fingerprints: [String: String] { fingerprintOverride ?? caps.mapValues { "mock-effective-cap-\($0)" } }
    private var scopes: [String: String] { scopeOverride ?? caps.mapValues { _ in "mock-effective-scope" } }
    private var activities: [String: String] { activityOverride ?? caps.mapValues { _ in "flint.openLimit.open-a.r1" } }
    private func advance(_ seconds: TimeInterval) { now = now.addingTimeInterval(seconds); monotonic += seconds }
    private func ledger(importing legacy: FlintLegacyValue = .absent, established: Bool = false) -> FlintProtectionLedger {
        FlintProtectionLedger(directory: directory, clock: clock, lockTimeout: 10,
            initializedMarker: { self.marker }, setInitializedMarker: { self.marker = $0 },
            migrate: { state, at in
                state.importLegacyOpenCredits(legacy, targetKeys: self.targets, established: established,
                                              at: at, calendar: self.calendar)
            })
    }
    private func service(_ ledger: FlintProtectionLedger? = nil,
                         recoveryGate: @escaping () -> FlintPassRecoveryGate = { .enforcing }) -> FlintOpenCreditService {
        FlintOpenCreditService(ledger: ledger ?? self.ledger(), clock: clock, context: {
            let blocking = FlintOpenCreditBlocking.query(target: openAppKey, kind: .application, stores: self.contributors)
            return self.unavailableContext ? nil : .init(coveringCaps: self.caps, targetKeys: self.targets,
                blockedBy: self.block ?? blocking.reason, blockingContributors: blocking.contributors,
                restoration: self.restoration, fingerprints: self.fingerprints, scopes: self.scopes, activities: self.activities)
        }, register: { grant, remaining in
            self.order.append("register")
            if self.refuses { throw FlintOpenCreditRefusal.denied(.registrationFailed) }
            self.registrations[grant.activityName] = remaining
        }, registered: { self.registrations[$0] != nil }, release: { grant in
            XCTAssertTrue(self.transitionHeld, "outer rule-transition lock spans commit and native release")
            self.order.append("release")
            self.released.append(grant.targetKey)
            // A separate transaction would be nested here, so inspect durable bytes directly.
            do {
                let bytes = try Data(contentsOf: self.directory.appendingPathComponent("ledger.json"))
                let durable = try FlintProtectionLedger.makeDecoder().decode(FlintLedgerState.self, from: bytes)
                XCTAssertEqual(durable.openCredits.grants[grant.targetKey], grant, "persist before native release")
            } catch {
                XCTFail("Expected a readable committed grant before release")
            }
            XCTAssertNotNil(self.registrations[grant.activityName], "expiry registered before native release")
        }, reshield: { grant in self.shielded.append(grant.targetKey); self.order.append("reshield") },
        stop: { self.registrations[$0] = nil }, transition: { body in
            self.transitionLock.lock()
            defer { self.transitionLock.unlock() }
            guard self.transitionAvailable else { return false }
            self.transitionHeld = true
            defer { self.transitionHeld = false }
            body()
            return true
        }, authorized: { grant in
            self.unavailableContext ? nil : grant.authorizes(caps: self.caps, fingerprints: self.fingerprints,
                             scopes: self.scopes, activities: self.activities)
        }, recoveryGate: recoveryGate)
    }
    private func accepted(_ op: String = UUID().uuidString, using service: FlintOpenCreditService? = nil) throws -> FlintOpenCreditReceipt {
        try (service ?? self.service()).accept(target: openAppKey, operationID: op).get()
    }

    func testRecoveryRefusesNewCreditAndExpiryReshieldWithoutRefundPC41() throws {
        let grant = try accepted("before-pass").grant
        let before = try state().openCredits
        try ledger().transaction { state in _ = state.cancelAccessGrantsForPass() }.get()
        let suspended = service(recoveryGate: { .suspended(until: self.now.addingTimeInterval(3600)) })
        let registrationsBefore = registrations
        let releasesBefore = released
        XCTAssertEqual(suspended.preview(target: openAppKey).blockedBy, .unavailable)
        XCTAssertEqual(suspended.accept(target: openAppKey, operationID: "during-pass"), .failure(.denied(.unavailable)))
        advance(600)
        XCTAssertTrue(suspended.reconcile(activity: grant.activityName, callback: .end))
        let after = try state().openCredits
        XCTAssertEqual(after.counters, before.counters)
        XCTAssertTrue(after.grants.isEmpty)
        XCTAssertEqual(registrations, registrationsBefore)
        XCTAssertEqual(released, releasesBefore)
        XCTAssertTrue(shielded.isEmpty)
    }
    private func state() throws -> FlintLedgerState { try ledger().read().get() }
    private func denied(_ expected: FlintOpenCreditBlock, op: String = UUID().uuidString, using service: FlintOpenCreditService? = nil) {
        XCTAssertEqual((service ?? self.service()).accept(target: openAppKey, operationID: op), .failure(.denied(expected)))
    }

    func testPC28ThreeBoundedCreditsThenFourthDenied() throws {
        for index in 1...3 {
            let receipt = try accepted("op-\(index)")
            XCTAssertEqual(receipt.grant.duration, 300)
            XCTAssertEqual(receipt.remaining, 3 - index)
            advance(300)
            XCTAssertTrue(service().reconcile(activity: receipt.grant.activityName, callback: .warning))
        }
        denied(.exhausted)
        XCTAssertEqual(try state().openCredits.counters[openAppKey]?.used, 3)
        XCTAssertEqual(shielded.count, 3)
    }

    func testPC29ConcurrentDistinctRequestsWithOneLeftChargeOnce() throws {
        caps = ["open-a": 1]
        _ = try state()
        let lock = NSLock()
        var receipts: [FlintOpenCreditReceipt] = []
        DispatchQueue.concurrentPerform(iterations: 12) { index in
            let result = self.service().accept(target: openAppKey, operationID: "race-\(index)")
            lock.lock(); defer { lock.unlock() }
            if case let .success(receipt) = result { receipts.append(receipt) }
        }
        XCTAssertEqual(receipts.count, 12)
        XCTAssertEqual(Set(receipts.map { $0.grant.operationID }).count, 1)
        XCTAssertEqual(receipts.filter { !$0.replayed }.count, 1)
        XCTAssertEqual(try state().openCredits.counters[openAppKey]?.used, 1)
        XCTAssertEqual(registrations.count, 1)
    }

    func testPC30LastCreditRemainsLiveAtZeroRemaining() throws {
        caps = ["open-a": 1]
        let receipt = try accepted()
        XCTAssertEqual(receipt.remaining, 0)
        advance(299)
        XCTAssertTrue(service().reconcile(activity: receipt.grant.activityName, callback: .start))
        XCTAssertTrue(shielded.isEmpty)
        XCTAssertEqual(service().preview(target: openAppKey).grant?.remaining(at: instant), 1)
        advance(1)
        _ = service().reconcile(activity: receipt.grant.activityName, callback: .warning)
        XCTAssertEqual(shielded, [openAppKey])
    }

    func testPC23PC31RepeatedRequestsReturnUnchangedGrantAcrossProcessRestart() throws {
        now = now.addingTimeInterval(0.1234567)
        let first = try accepted("first")
        advance(100)
        let next = try accepted("different-surface", using: service(ledger()))
        XCTAssertTrue(next.replayed)
        XCTAssertEqual(first.grant, next.grant)
        XCTAssertEqual(next.grant.remaining(at: instant), 200)
        XCTAssertEqual(try state().openCredits.counters[openAppKey]?.used, 1)
        advance(200)
        _ = service().reconcile()
        denied(.staleOperation, op: "different-surface")
        XCTAssertEqual(try state().openCredits.counters[openAppKey]?.used, 1)
    }

    func testPC23ExpiredOperationCannotRecreateAccess() throws {
        let receipt = try accepted("once")
        advance(300)
        _ = service().reconcile(activity: receipt.grant.activityName, callback: .warning)
        denied(.staleOperation, op: "once")
        XCTAssertEqual(try state().openCredits.counters[openAppKey]?.used, 1)
    }

    func testExpiredOperationRemainsIdempotentAfterGeneralOperationMemoryEvictsIt() throws {
        let first = try accepted("original")
        advance(300); _ = service().reconcile(activity: first.grant.activityName, callback: .warning)
        _ = ledger().transaction { state in
            for index in 0..<(FlintLedgerState.operationMemory + 1) {
                state.remember(.init(id: "other-\(index)", kind: "other", result: "ok", at: self.now))
            }
        }
        XCTAssertNil(try state().operation("original"))
        denied(.staleOperation, op: "original")
        XCTAssertEqual(try state().openCredits.counters[openAppKey]?.used, 1)
    }

    func testNewIndependentOpenCauseDuringGrantDeniesWithoutAnotherCharge() throws {
        _ = try accepted()
        caps["new-independent-open"] = 1
        XCTAssertEqual(service().preview(target: openAppKey).blockedBy, .otherContributor)
        denied(.otherContributor)
        XCTAssertEqual(service().preview(target: openAppKey).blockedBy, .exhausted)
        XCTAssertNil(try state().openCredits.grants[openAppKey])
        XCTAssertEqual(try state().openCredits.counters[openAppKey]?.used, 1)
    }

    func testPostCommitRegistrationFailureReportsRecoveryAndKeepsConsumption() throws {
        var attempts = 0
        let adapter = FlintOpenCreditService(ledger: ledger(), clock: clock,
            context: { .init(coveringCaps: self.caps, targetKeys: self.targets, restoration: self.restoration, fingerprints: self.fingerprints) }, register: { _, _ in
                attempts += 1
                if attempts > 1 { throw FlintOpenCreditRefusal.denied(.registrationFailed) }
            }, registered: { _ in false }, release: { _ in XCTFail("repair refused") }, reshield: { _ in }, stop: { _ in })
        denied(.applying, using: adapter)
        XCTAssertEqual(try state().openCredits.counters[openAppKey]?.used, 1)
        XCTAssertNotNil(try state().openCredits.grants[openAppKey])
    }

    func testStartCallbackRepairsClockChangeOnceWithoutRegistrationLoop() throws {
        let first = try accepted()
        advance(100); now = now.addingTimeInterval(3600)
        _ = service().reconcile(activity: first.grant.activityName, callback: .start)
        XCTAssertEqual(registrations[first.grant.activityName], 200)
        let count = order.filter { $0 == "register" }.count
        _ = service().reconcile(activity: first.grant.activityName, callback: .start)
        XCTAssertEqual(order.filter { $0 == "register" }.count, count)
        XCTAssertTrue(shielded.isEmpty)
    }

    func testPC32SessionScheduleAndExhaustedTimeLimitDenyWithoutCharge() throws {
        for kind: FlintOpenCreditContributorKind in [.session, .schedule, .timeLimit] {
            contributors = [.init(kind: kind, applications: [openAppKey])]
            denied(.otherContributor)
            XCTAssertEqual(service().preview(target: openAppKey).blockingContributors, [kind])
        }
        XCTAssertEqual(try state().openCredits.counters[openAppKey]?.used, 0)
        XCTAssertTrue(registrations.isEmpty); XCTAssertTrue(released.isEmpty)
    }

    func testPC33UnprovenCategoryOverlapDeniesWithoutCharge() throws {
        contributors = [.init(kind: .schedule, applicationCategoryExceptions: [])]
        denied(.categoryOverlap)
        XCTAssertEqual(service().preview(target: openAppKey).blockedBy, .categoryOverlap)
        XCTAssertEqual(FlintOpenCreditBlock.categoryOverlap.message,
                       "Another category rule may still block this app; no credit used.")
        XCTAssertEqual(try state().openCredits.counters[openAppKey]?.used, 0)
        XCTAssertTrue(released.isEmpty)
    }

    func testContributorQueryDistinguishesUnspentLimitExplicitDomainsAndProvenExceptions() {
        let unspent = FlintOpenCreditContributor(kind: .timeLimit)
        XCTAssertNil(FlintOpenCreditBlocking.query(target: openAppKey, kind: .application, stores: [unspent]).reason)
        let site = FlintOpenCreditContributor(kind: .schedule, webDomains: ["site"])
        XCTAssertEqual(FlintOpenCreditBlocking.query(target: "site", kind: .webDomain, stores: [site]).reason, .otherContributor)
        let category = FlintOpenCreditContributor(kind: .schedule, applicationCategoryExceptions: [openAppKey], webCategoryExceptions: [])
        XCTAssertNil(FlintOpenCreditBlocking.query(target: openAppKey, kind: .application, stores: [category]).reason)
        XCTAssertEqual(FlintOpenCreditBlocking.query(target: "site", kind: .webDomain, stores: [category]).reason, .categoryOverlap)
        XCTAssertEqual(FlintOpenCreditBlocking.query(target: openAppKey, kind: .application, stores: nil).reason, .unavailable)
    }

    func testPC32SafariFilterDeniesDomainCreditWithoutChargeButDoesNotBlockAppCredit() throws {
        let filter = FlintOpenCreditContributor(kind: .schedule, webContentMayBlock: true)
        XCTAssertEqual(FlintOpenCreditBlocking.query(target: "opaque-domain", kind: .webDomain, stores: [filter]).reason,
                       .otherContributor)
        XCTAssertNil(FlintOpenCreditBlocking.query(target: openAppKey, kind: .application, stores: [filter]).reason)
        block = FlintOpenCreditBlocking.query(target: "opaque-domain", kind: .webDomain, stores: [filter]).reason
        denied(.otherContributor)
        XCTAssertEqual(try state().openCredits.counters[openAppKey]?.used, 0)
        XCTAssertTrue(registrations.isEmpty); XCTAssertTrue(released.isEmpty)
    }

    func testPC34SharedMinimumCapAndRenameNeverReset() throws {
        caps = ["open-a": 2, "open-b": 5]
        let first = try accepted()
        XCTAssertEqual(first.grant.coveredCauses, ["open-a", "open-b"])
        XCTAssertEqual(service().preview(target: openAppKey).cap, 2)
        advance(300); _ = service().reconcile()
        var renamed = FlintOpenLimitRule(id: "open-a", name: "Original", opensAllowed: 2)
        let before = try FlintOpenCredit.effectiveFingerprint(for: renamed)
        renamed.name = "Renamed"
        XCTAssertEqual(renamed.id, "open-a")
        XCTAssertEqual(try FlintOpenCredit.effectiveFingerprint(for: renamed), before)
        XCTAssertEqual(try accepted().remaining, 0)
        XCTAssertEqual(try state().openCredits.counters.count, 1)
    }

    func testQueuedFutureChangeKeepsEffectiveFingerprintAndLiveGrantUnchanged() throws {
        let rule = FlintOpenLimitRule(id: "open-a", name: "Open", opensAllowed: 3)
        var fields = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(rule)) as? [String: Any])
        let window: [String: Any] = ["start": now.timeIntervalSinceReferenceDate, "end": now.addingTimeInterval(86_400).timeIntervalSinceReferenceDate]
        var metadata: [String: Any] = ["revision": 1, "activityRevision": 1, "contractVersion": 12,
            "timeZoneID": "UTC", "usesLegacyActivityName": false, "requiresTierReview": false, "occurrence": window,
            "incarnation": UUID().uuidString]
        fields["protection"] = metadata
        let before = try JSONDecoder().decode(FlintOpenLimitRule.self, from: JSONSerialization.data(withJSONObject: fields))
        let originalFingerprint = try FlintOpenCredit.effectiveFingerprint(for: before)
        fingerprintOverride = [rule.id: originalFingerprint]
        let first = try accepted()
        metadata["revision"] = 2 // #162 queues a future change without moving activityRevision
        metadata["queuedChange"] = ["action": "delete", "baseRevision": 2, "window": window, "fingerprint": "future-fixture"]
        fields["protection"] = metadata
        let queued = try JSONDecoder().decode(FlintOpenLimitRule.self, from: JSONSerialization.data(withJSONObject: fields))
        let queuedFingerprint = try FlintOpenCredit.effectiveFingerprint(for: queued)
        XCTAssertEqual(queuedFingerprint, originalFingerprint)
        fingerprintOverride = [rule.id: queuedFingerprint]
        advance(100)
        let next = try accepted()
        XCTAssertEqual(next.grant, first.grant)
        XCTAssertEqual(next.grant.coveredFingerprints[rule.id], originalFingerprint)
        XCTAssertEqual(next.grant.remaining(at: instant), 200)
        XCTAssertEqual(try state().openCredits.counters[openAppKey]?.used, 1)
    }

    func testCapDecreaseAloneDoesNotRevokeOrExtendAnAcceptedGrant() throws {
        let first = try accepted()
        caps = ["open-a": 0]
        activityOverride = ["open-a": "flint.openLimit.open-a.r2"]
        advance(100)
        let next = try accepted()
        XCTAssertEqual(next.grant, first.grant)
        XCTAssertEqual(next.remaining, 0)
        XCTAssertEqual(next.grant.remaining(at: instant), 200)
        XCTAssertEqual(try state().openCredits.counters[openAppKey]?.used, 1)
    }

    func testCapIncreaseAloneKeepsAcceptedDeadlineAndConsumption() throws {
        let first = try accepted()
        caps = ["open-a": 5]; activityOverride = ["open-a": "flint.openLimit.open-a.r2"]
        advance(100)
        let next = try accepted()
        XCTAssertEqual(next.grant, first.grant)
        XCTAssertEqual(next.remaining, 4)
        XCTAssertEqual(next.grant.remaining(at: instant), 200)
        XCTAssertEqual(try state().openCredits.counters[openAppKey]?.used, 1)
    }

    func testUnreadableRulesKeepPaidGrantUntilItsFrozenDeadline() throws {
        let first = try accepted()
        unavailableContext = true
        advance(100)
        XCTAssertTrue(service().reconcile(activity: first.grant.activityName, callback: .warning))
        XCTAssertEqual(try state().openCredits.grants[openAppKey], first.grant)
        XCTAssertTrue(shielded.isEmpty)
        denied(.unavailable)
        advance(200)
        XCTAssertTrue(service().reconcile(activity: first.grant.activityName, callback: .warning))
        XCTAssertNil(try state().openCredits.grants[openAppKey])
        XCTAssertEqual(shielded, [openAppKey])
        XCTAssertEqual(try state().openCredits.counters[openAppKey]?.used, 1)
    }

    func testBoundPrunesOldestFinishedIdentityAtResetInsteadOfPermanentlyDisablingQuota() throws {
        _ = try state()
        _ = ledger().transaction { state in
            for index in 0..<(FlintOpenCreditState.maximumTargets - 1) {
                let key = "old-\(index)"
                state.openCredits.counters[key] = .init(targetKey: key, periodStart: state.openCredits.periodStart!, used: 2,
                                                       lastSeen: self.now.addingTimeInterval(-Double(index + 1)))
                state.openCredits.knownTargets.insert(key)
            }
        }
        targets.insert("replacement")
        advance(12 * 3600)
        XCTAssertTrue(service().reconcile())
        let quota = try state().openCredits
        XCTAssertEqual(quota.counters.count, FlintOpenCreditState.maximumTargets)
        XCTAssertEqual(quota.counters["replacement"]?.used, 0)
        XCTAssertNil(quota.counters["old-4094"], "oldest completed identity is pruned")
        XCTAssertEqual(try accepted().remaining, 2)
    }

    func testPreviousPeriodDelayedAliasCannotChargeTheNewPoolAfterGeneralHistoryEviction() throws {
        now = ISO8601DateFormatter().date(from: "2026-10-28T23:59:00Z")!
        _ = try accepted("original")
        _ = try accepted("alias")
        advance(60)
        XCTAssertTrue(service().reconcile())
        _ = ledger().transaction { $0.operations.removeAll() }
        denied(.staleOperation, op: "alias")
        denied(.staleOperation, op: "original")
        XCTAssertEqual(try state().openCredits.counters[openAppKey]?.used, 0)
        XCTAssertEqual(try accepted("new-period").remaining, 2)
    }

    func testCommittedTierOrSelectionChangeClosesGrantWithoutNewCharge() throws {
        let first = try accepted("first")
        fingerprintOverride = ["open-a": "new-tier"]
        scopeOverride = ["open-a": "new-tier-scope"]
        activityOverride = ["open-a": "flint.openLimit.open-a.r2"]
        XCTAssertEqual(service().preview(target: openAppKey).blockedBy, .otherContributor)
        denied(.otherContributor, op: "stale-revision")
        XCTAssertEqual(shielded, [openAppKey])
        XCTAssertNil(registrations[first.grant.activityName])
        XCTAssertNil(try state().openCredits.grants[openAppKey])
        XCTAssertEqual(try state().openCredits.counters[openAppKey]?.used, 1)
    }

    func testRecreatedCauseOrUnclassifiedRevisionCannotReuseLiveGrant() throws {
        _ = try accepted()
        caps = ["open-a": 2]
        activityOverride = ["open-a": "flint.openLimit.open-a.r0"]
        denied(.otherContributor)
        XCTAssertEqual(try state().openCredits.counters[openAppKey]?.used, 1)
        XCTAssertEqual(shielded, [openAppKey])
    }

    func testEffectiveTierRevocationPersistsBeforeAChangeBackCanReplayIt() throws {
        let first = try accepted("original-tier")
        fingerprintOverride = ["open-a": "changed-tier"]
        scopeOverride = ["open-a": "changed-tier"]
        XCTAssertTrue(service().reconcile(activity: first.grant.activityName, callback: .start))
        XCTAssertNil(try state().openCredits.grants[openAppKey])
        fingerprintOverride = nil; scopeOverride = nil
        denied(.staleOperation, op: "original-tier")
        XCTAssertEqual(try state().openCredits.counters[openAppKey]?.used, 1)
        XCTAssertEqual(shielded, [openAppKey])
    }

    func testUnavailableOuterTransitionLockNeverTouchesLedgerRegistrarOrStores() throws {
        transitionAvailable = false
        denied(.unavailable)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("ledger.json").path))
        XCTAssertTrue(order.isEmpty)
        XCTAssertNil(marker)
    }

    func testPC35MidnightClipsAndReshieldsBeforeNewPeriodAcceptance() throws {
        now = ISO8601DateFormatter().date(from: "2026-10-28T23:58:00Z")!
        _ = try state()
        XCTAssertEqual(service().preview(target: openAppKey).duration, 120, "preview discloses clipped access")
        let first = try accepted()
        XCTAssertEqual(first.grant.duration, 120)
        XCTAssertEqual(first.grant.deadline, calendar.dateInterval(of: .day, for: now)?.end)
        advance(120)
        let second = try accepted()
        XCTAssertEqual(second.grant.duration, 300)
        XCTAssertEqual(try state().openCredits.counters[openAppKey]?.used, 1)
        let reshield = try XCTUnwrap(order.firstIndex(of: "reshield"))
        XCTAssertLessThan(reshield, order.lastIndex(of: "register")!)
        XCTAssertNotEqual(first.grant.activityName, second.grant.activityName)
    }

    func testPC36OffOnDeleteRecreateRetainsTargetCount() throws {
        let first = try accepted()
        advance(300); _ = service().reconcile(activity: first.grant.activityName, callback: .warning)
        caps = [:]
        denied(.notOpenLimited)
        caps = ["recreated": 3]
        XCTAssertEqual(try accepted().remaining, 1)
        XCTAssertEqual(try state().openCredits.counters[openAppKey]?.used, 2)
    }

    func testDeletedTargetIdentitySurvivesMidnightAndGetsOnlyTheNewPeriodPool() throws {
        _ = try accepted()
        caps = [:]; targets = []
        advance(12 * 3600)
        _ = service().reconcile()
        XCTAssertEqual(try state().openCredits.counters[openAppKey]?.used, 0)
        caps = ["recreated": 3]; targets = [openAppKey]
        XCTAssertEqual(try accepted().remaining, 2)
        XCTAssertEqual(try state().openCredits.counters[openAppKey]?.used, 1)
    }

    func testPC37MissingInitializedCounterNeverBecomesZero() throws {
        _ = try state()
        _ = ledger().transaction { $0.openCredits.counters[openAppKey] = nil }
        denied(.unavailable)
        XCTAssertNil(service().preview(target: openAppKey).remaining)
        XCTAssertTrue(released.isEmpty)
    }

    func testPC37CorruptNegativeCounterAndUnavailableContextDeny() throws {
        _ = try state()
        _ = ledger().transaction { $0.openCredits.counters[openAppKey]?.used = -1 }
        denied(.unavailable)
        unavailableContext = true
        denied(.unavailable)
        XCTAssertTrue(registrations.isEmpty)
    }

    func testPC37UnknownSchemaAndDeletedInitializedLedgerDeny() throws {
        _ = try state()
        let file = directory.appendingPathComponent("ledger.json")
        try Data(#"{"version":999}"#.utf8).write(to: file)
        denied(.unavailable)
        try FileManager.default.removeItem(at: file)
        denied(.unavailable)
        XCTAssertTrue(released.isEmpty)
    }

    func testPC37BusyLedgerDeniesWithoutReleaseOrDefault() throws {
        _ = try state()
        let fd = open(directory.appendingPathComponent("ledger.lock").path, O_RDWR)
        XCTAssertGreaterThanOrEqual(fd, 0); XCTAssertEqual(flock(fd, LOCK_EX), 0)
        defer { flock(fd, LOCK_UN); close(fd) }
        var ticks = 0.0
        let clock = FlintClock(now: { self.now }, monotonic: { ticks += 1; return ticks },
                               bootSessionID: { self.boot }, calendar: { self.calendar })
        let busy = FlintProtectionLedger(directory: directory, clock: clock, lockTimeout: 0,
                                          initializedMarker: { self.marker }, setInitializedMarker: { _ in })
        denied(.unavailable, using: service(busy))
        let reconcile = FlintOpenCreditService(ledger: busy, clock: clock, context: { nil },
            register: { _, _ in XCTFail("busy") }, registered: { _ in false },
            release: { _ in XCTFail("busy") }, reshield: { _ in XCTFail("busy") }, stop: { _ in XCTFail("busy") },
            unavailable: { XCTFail("busy must not write fallback shields outside the transaction") })
        XCTAssertFalse(reconcile.reconcile())
        XCTAssertTrue(released.isEmpty)
    }

    func testPC37BusyShieldFallbackPreservesValidPeekedGrant() throws {
        caps = ["open-a": 1]
        let receipt = try accepted()
        let fd = open(directory.appendingPathComponent("ledger.lock").path, O_RDWR)
        XCTAssertGreaterThanOrEqual(fd, 0); XCTAssertEqual(flock(fd, LOCK_EX), 0)
        defer { flock(fd, LOCK_UN); close(fd) }
        var ticks = 0.0
        let timeoutClock = FlintClock(now: { self.now }, monotonic: { ticks += 1; return ticks },
            bootSessionID: { self.boot }, calendar: { self.calendar })
        let busy = FlintProtectionLedger(directory: directory, clock: timeoutClock, lockTimeout: 0,
            initializedMarker: { self.marker }, setInitializedMarker: { _ in })
        for _ in 0..<2 {
            let result = busy.transaction { _ in XCTFail("both shield transactions must be busy") }
            guard case .failure(.busy) = result else { return XCTFail("expected busy") }
        }
        // The same read-only fallback used after both retries preserves a last-credit grant;
        // native application separately requires its live deadline and registered carrier.
        let fallback = FlintOpenCredit.fallbackGrants(peek: try busy.peek().get())
        XCTAssertEqual(fallback, [openAppKey: receipt.grant])
        XCTAssertEqual(fallback[openAppKey]?.remaining(at: instant), 300)
        XCTAssertNotNil(registrations[receipt.grant.activityName])
        XCTAssertTrue(shielded.isEmpty)
    }

    func testPC37ShieldFallbackRejectsDecodableInvalidGrantState() throws {
        _ = try accepted()
        let valid = try state()
        for missingOperation in [true, false] {
            var invalid = valid
            if missingOperation { invalid.openCredits.acceptedOperations.removeAll() }
            else { invalid.openCredits.carrierCheckpoints.removeAll() }
            let bytes = try FlintProtectionLedger.makeEncoder().encode(invalid)
            let peeked = try FlintProtectionLedger.makeDecoder().decode(FlintLedgerState.self, from: bytes)
            XCTAssertFalse(peeked.openCredits.isValid)
            XCTAssertTrue(FlintOpenCredit.fallbackGrants(peek: peeked).isEmpty,
                          "invalid state must apply the full selection")
        }
    }

    func testPC37ShieldFallbackWithNoLedgerOrUnreadablePeekAppliesFullSelection() throws {
        XCTAssertTrue(FlintOpenCredit.fallbackGrants(peek: nil).isEmpty)
        _ = try accepted()
        try Data(#"{"version":999}"#.utf8).write(to: directory.appendingPathComponent("ledger.json"))
        let peek = try? ledger().peek().get()
        XCTAssertNil(peek)
        XCTAssertTrue(FlintOpenCredit.fallbackGrants(peek: peek).isEmpty)
    }

    func testPC38RotatedIdentityKeepsOldCountAndNoMidPeriodPool() throws {
        _ = try accepted()
        targets = ["rotated"]
        XCTAssertEqual(service().accept(target: "rotated", operationID: "rotate"), .failure(.denied(.identityNeedsReselection)))
        let stored = try state()
        XCTAssertEqual(stored.openCredits.counters[openAppKey]?.used, 1)
        XCTAssertNil(stored.openCredits.counters["rotated"])
        XCTAssertTrue(stored.openCredits.pendingTargets.contains("rotated"))
    }

    func testNonpositiveCapDoesNotChargeOrRegister() throws {
        for cap in [0, -2] { caps = ["open-a": cap]; denied(.exhausted) }
        XCTAssertEqual(try state().openCredits.counters[openAppKey]?.used, 0)
        XCTAssertTrue(registrations.isEmpty)
    }

    func testCategoriesWithoutIndividualTargetsNeverReceiveCredits() throws {
        caps = [:]; targets = []
        denied(.notOpenLimited)
        XCTAssertTrue(try state().openCredits.counters.isEmpty)
        XCTAssertTrue(registrations.isEmpty); XCTAssertTrue(released.isEmpty)
    }

    func testCommitFailureAfterRegistrationDoesNotReleaseOrPersistACharge() throws {
        _ = try state()
        let file = directory.appendingPathComponent("ledger.json")
        let saved = directory.appendingPathComponent("before.json")
        let failing = FlintOpenCreditService(ledger: ledger(), clock: clock,
            context: { .init(coveringCaps: self.caps, targetKeys: self.targets, restoration: self.restoration, fingerprints: self.fingerprints) },
            register: { grant, remaining in
                self.registrations[grant.activityName] = remaining
                try FileManager.default.moveItem(at: file, to: saved)
                try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
            }, registered: { self.registrations[$0] != nil }, release: { _ in XCTFail("no durable commit") },
            reshield: { _ in }, stop: { self.registrations[$0] = nil })
        denied(.unavailable, using: failing)
        XCTAssertTrue(registrations.isEmpty)
        try FileManager.default.removeItem(at: file)
        try FileManager.default.moveItem(at: saved, to: file)
        XCTAssertEqual(try state().openCredits.counters[openAppKey]?.used, 0)
        XCTAssertTrue(try state().openCredits.grants.isEmpty)
    }

    func testCommittedGrantRecoversAfterDeathBeforeNativeReleaseWithoutSecondCharge() throws {
        let result = ledger().transaction { state in
            state.acceptOpenCredit(target: openAppKey, operationID: "crash", coveringCaps: self.caps, coveringFingerprints: self.fingerprints,
                targetKeys: self.targets, restoration: self.restoration, at: self.instant, blocking: { nil }, register: { grant in
                    self.registrations[grant.activityName] = grant.duration
                }, reshield: { _ in })
        }
        let first = try result.get().get()
        XCTAssertTrue(released.isEmpty)
        advance(50)
        let retry = try accepted("crash")
        XCTAssertTrue(retry.replayed)
        XCTAssertEqual(retry.grant, first.grant)
        XCTAssertEqual(retry.grant.remaining(at: instant), 250)
        XCTAssertEqual(try state().openCredits.counters[openAppKey]?.used, 1)
    }

    func testPC75RegistrationFailureSpendsNothingAndNeverReleases() throws {
        refuses = true
        denied(.registrationFailed)
        XCTAssertEqual(try state().openCredits.counters[openAppKey]?.used, 0)
        XCTAssertTrue(try state().openCredits.grants.isEmpty)
        XCTAssertTrue(released.isEmpty)
    }

    func testPC76EarlyDuplicateAndMissedWarningsAreIdempotent() throws {
        let first = try accepted()
        advance(100)
        _ = service().reconcile(activity: first.grant.activityName, callback: .warning)
        XCTAssertTrue(shielded.isEmpty)
        XCTAssertEqual(registrations[first.grant.activityName], 200)
        advance(800)
        _ = service().reconcile(activity: first.grant.activityName, callback: .end)
        _ = service().reconcile(activity: first.grant.activityName, callback: .warning)
        XCTAssertEqual(shielded, [openAppKey])
        XCTAssertEqual(try state().operation(first.grant.operationID + ".expiry")?.result, "missed_warning_recovered")
        XCTAssertEqual(try state().openCredits.counters[openAppKey]?.used, 1)
    }

    func testMissingCarrierRepairFailureClosesWithoutRefund() throws {
        _ = try accepted()
        registrations = [:]; refuses = true
        _ = service().reconcile()
        XCTAssertEqual(shielded, [openAppKey])
        XCTAssertTrue(try state().openCredits.grants.isEmpty)
        XCTAssertEqual(try state().openCredits.counters[openAppKey]?.used, 1)
    }

    func testCorruptLedgerCarrierInvokesOnlyScopedKnownRuleRecoveryWithoutRefill() throws {
        let first = try accepted()
        var stores: [String: Set<String>] = ["flintO.open-a": ["sibling"], "session": ["unrelated"]]
        let bytes = Data("corrupt ledger".utf8)
        let file = directory.appendingPathComponent("ledger.json")
        try bytes.write(to: file)
        let recovery = FlintOpenCreditService(ledger: ledger(), clock: clock,
            context: { nil }, register: { _, _ in XCTFail("unavailable never registers") },
            registered: { _ in false }, release: { _ in XCTFail("unavailable never releases") },
            reshield: { _ in XCTFail("corrupt grant cannot supply a target") }, stop: { _ in },
            unavailable: { stores["flintO.open-a", default: []].insert(openAppKey) })
        XCTAssertFalse(recovery.reconcile(activity: first.grant.activityName, callback: .warning))
        XCTAssertEqual(stores["flintO.open-a"], ["sibling", openAppKey])
        XCTAssertEqual(stores["session"], ["unrelated"])
        XCTAssertEqual(try Data(contentsOf: file), bytes)
        XCTAssertEqual(marker, first.grant.grantedAt.wall)
    }

    func testCorruptRuleJSONMidGrantRestoresOnlyFrozenTargetAndCoveredStores() throws {
        let suite = "flint.tests.open-restoration.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let rule = FlintOpenLimitRule(id: "open-a", name: "Test", opensAllowed: 1)
        FlintOpenLimitRule.saveAll([rule], to: defaults)
        var stores: [String: Set<String>] = [rule.storeName: [openAppKey, "sibling"], "unrelated": ["foreign"]]
        let adapter = FlintOpenCreditService(ledger: ledger(), clock: clock, context: {
            guard let rules = FlintDesiredRules.load(FlintOpenLimitRule.self, key: .openLimits, from: defaults) else { return nil }
            let caps = Dictionary(uniqueKeysWithValues: rules.filter(\.enabled).map { ($0.id, $0.opensAllowed) })
            return .init(coveringCaps: caps, targetKeys: [openAppKey], restoration: self.restoration, fingerprints: self.fingerprints)
        }, register: { grant, remaining in self.registrations[grant.activityName] = remaining },
        registered: { self.registrations[$0] != nil }, release: { grant in
            for name in grant.restoration.storeNames { stores[name]?.remove(grant.targetKey) }
        }, reshield: { grant in
            XCTAssertNil(FlintDesiredRules.load(FlintOpenLimitRule.self, key: .openLimits, from: defaults))
            XCTAssertTrue(grant.restoration.restore(as: String.self, target: grant.targetKey,
                coveredCauses: grant.coveredCauses) { name, token in
                    XCTAssertEqual(token, "app")
                    stores[name, default: []].insert(grant.targetKey)
                })
        }, stop: { self.registrations[$0] = nil })
        let first = try accepted(using: adapter)
        XCTAssertEqual(stores[rule.storeName], ["sibling"])
        defaults.set(Data("broken rules JSON".utf8), forKey: FlintRuleStoreKey.openLimits.rawValue)
        advance(300)
        XCTAssertTrue(adapter.reconcile(activity: first.grant.activityName, callback: .warning))
        XCTAssertEqual(stores[rule.storeName], [openAppKey, "sibling"])
        XCTAssertEqual(stores["unrelated"], ["foreign"])
        XCTAssertTrue(try state().openCredits.grants.isEmpty, "prunes the opaque restoration payload with its grant")
        XCTAssertEqual(try state().openCredits.counters[openAppKey]?.used, 1)
    }

    func testRestorationRejectsExtraTokensOrUnownedStores() throws {
        let two = FlintOpenCreditRestoration(kind: .application, encodedToken: Data(#"["app","other"]"#.utf8),
                                            storeNames: ["flintO.open-a"])
        XCTAssertFalse(two.restore(as: String.self, target: two.targetKey, coveredCauses: ["open-a"]) { _, _ in XCTFail() })
        let wrongStore = FlintOpenCreditRestoration(kind: .application, encodedToken: openAppPayload, storeNames: ["flint"])
        XCTAssertFalse(wrongStore.restore(as: String.self, target: openAppKey, coveredCauses: ["open-a"]) { _, _ in XCTFail() })
        XCTAssertTrue(restoration.restore(as: String.self, target: openAppKey, coveredCauses: ["open-a"],
                                          currentTargets: [:]) { _, _ in XCTFail("valid disabled/deleted rules stay clear") })
    }

    func testPC54PC55WallJumpsDoNotRefreshOrExtendCredits() throws {
        let first = try accepted()
        advance(100); now = now.addingTimeInterval(3 * 86_400)
        _ = service().reconcile()
        XCTAssertEqual(service().preview(target: openAppKey).grant?.remaining(at: instant), 200)
        XCTAssertTrue(service().preview(target: openAppKey).timeUncertain)
        now = now.addingTimeInterval(-6 * 86_400)
        _ = service().reconcile()
        XCTAssertEqual(try state().openCredits.counters[openAppKey]?.used, 1)
        XCTAssertEqual(first.grant.remaining(at: instant), 200)
        XCTAssertEqual(try state().openCredits.resetRemaining, 12 * 3600 - 100)
    }

    func testPC59PC60RebootClosesAccessAndPreservesQuotaRemaining() throws {
        _ = try accepted()
        advance(100); _ = service().reconcile()
        let reset = try state().openCredits.resetRemaining
        boot = "boot-b"; monotonic = 10; now = now.addingTimeInterval(5 * 86_400)
        _ = service().reconcile()
        XCTAssertEqual(shielded, [openAppKey])
        XCTAssertEqual(try state().openCredits.counters[openAppKey]?.used, 1)
        XCTAssertEqual(try state().openCredits.resetRemaining, reset)
    }

    func testSavedQuotaZoneAndDSTBoundaryUseElapsedTime() throws {
        var zone = calendar; zone.timeZone = TimeZone(identifier: "America/New_York")!
        now = ISO8601DateFormatter().date(from: "2026-11-01T04:00:00Z")! // fall-back midnight
        var stored = FlintLedgerState(initializedAt: now)
        stored.importLegacyOpenCredits(.absent, targetKeys: [openAppKey], established: false, at: instant, calendar: zone)
        XCTAssertEqual(stored.openCredits.resetRemaining, 25 * 3600)
        XCTAssertEqual(stored.openCredits.quotaZone, "America/New_York")
    }

    func testCarrierMathAndUniqueNames() throws {
        for remaining in [1, 120, 300] {
            let plan = FlintOpenCreditCarrierPlan(start: now, remaining: Double(remaining))
            XCTAssertEqual(plan.warningTime.second, 900 - remaining)
            XCTAssertEqual(calendar.date(from: plan.intervalEnd)!.timeIntervalSince(calendar.date(from: plan.intervalStart)!), 900)
        }
        let grant = try accepted().grant
        XCTAssertTrue(FlintOpenCredit.isCarrier(grant.activityName))
        XCTAssertEqual(grant.activityName.count, "flint.open.".count + 16)
        XCTAssertFalse(FlintOpenCredit.isCarrier("flint.openLimit.rule"))
        XCTAssertFalse(FlintOpenCredit.isCarrier("flint.open.unknown"))
    }

    func testPreviewNeverSpendsRegistersOrReleases() throws {
        XCTAssertEqual(service().preview(target: openAppKey).blockedBy, .unavailable)
        let file = directory.appendingPathComponent("ledger.json")
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path), "pure preview cannot initialize or migrate")
        _ = try state()
        let original = try Data(contentsOf: file)
        XCTAssertEqual(service().preview(target: openAppKey).remaining, 3)
        XCTAssertEqual(service().preview(target: openAppKey).cap, 3)
        XCTAssertTrue(registrations.isEmpty); XCTAssertTrue(released.isEmpty)
        XCTAssertEqual(try state().openCredits.counters[openAppKey]?.used, 0)
        XCTAssertEqual(try Data(contentsOf: file), original)
    }

    // MARK: Pass-only exit (shield copy)

    /// The shield names the pass only when no covering limit allows an ordinary exit now.
    func testPassOnlyRequiresEveryCoveringLimitToRefuseOrdinaryWeakening() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func rule(_ id: String, _ tier: BreakLevel, enabled: Bool = true,
                  protection: FlintRuleProtection? = .init(timeZoneID: "UTC")) -> FlintOpenLimitRule {
            var rule = FlintOpenLimitRule(id: id, name: id, opensAllowed: 1, breakLevel: tier, enabled: enabled)
            rule.protection = protection
            return rule
        }
        let fixed = FlintClock(now: { now }, monotonic: { 500 }, bootSessionID: { "boot" }, calendar: { .current })
        func passOnly(_ rules: [FlintOpenLimitRule]) -> Bool {
            FlintOpenCredit.exitCauses(covering: rules, clock: fixed).map(FlintOpenCreditExit.requiresPass) ?? false
        }
        XCTAssertTrue(passOnly([rule("a", .hardcore)]))
        XCTAssertTrue(passOnly([rule("a", .hardcore), rule("b", .hardcore)]))
        XCTAssertTrue(passOnly([rule("a", .hardcore), rule("off", .easy, enabled: false)]), "disabled rules don't cover")
        XCTAssertFalse(passOnly([]), "no covering limit makes no claim")
        XCTAssertFalse(passOnly([rule("a", .easy)]))
        XCTAssertFalse(passOnly([rule("a", .harder)]), "Harder allows an edit after its wait")
        // An Easy sibling can be switched off at once, restoring the Hardcore cap's credits.
        XCTAssertFalse(passOnly([rule("a", .hardcore), rule("b", .easy)]))
        XCTAssertFalse(passOnly([rule("a", .hardcore), rule("b", .harder)]))
        // A migrated occurrence keeps the old build's free edits until it ends (§12).
        XCTAssertFalse(passOnly([rule("a", .hardcore, protection: .init(timeZoneID: "UTC",
                                     legacyRightsUntil: now.addingTimeInterval(3600)))]))
        XCTAssertTrue(passOnly([rule("a", .hardcore, protection: .init(timeZoneID: "UTC",
                                    legacyRightsUntil: now.addingTimeInterval(-1)))]), "expired legacy right")
        // A due queued change is applied at the next reconcile and may open an ordinary exit.
        func queued(_ end: TimeInterval) -> FlintOpenLimitRule {
            var hardcore = rule("q", .hardcore)
            hardcore.protection?.queuedChange = .init(action: .turnOff, baseRevision: 1,
                window: .init(start: now.addingTimeInterval(end - 86_400), end: now.addingTimeInterval(end)),
                snapshot: nil, fingerprint: "f")
            return hardcore
        }
        XCTAssertNil(FlintOpenCredit.exitCauses(covering: [queued(-1)], clock: fixed), "due queue makes no claim")
        XCTAssertFalse(passOnly([queued(0)]))
        XCTAssertTrue(passOnly([queued(3600)]), "a future queue keeps the current commitment")
        // Read without migration: pre-contract rights apply, so no pass-only claim.
        XCTAssertFalse(passOnly([rule("a", .hardcore, protection: nil)]))
        // An inactive cause allows edits; the predicate itself never claims for one.
        XCTAssertFalse(FlintOpenCreditExit.requiresPass([.init(causeID: "x", kind: .openLimit, tier: .hardcore,
                                                              isActive: false)]))
    }

    /// The shield resolves time like the arbiter (#185): same-boot elapsed time on the
    /// rule's anchor, not the wall clock, in both directions.
    func testPassOnlyUsesTrustedRuleTimeAcrossWallJumps() {
        let anchorTime = Date(timeIntervalSince1970: 1_800_000_000)
        let anchor = FlintRuleTimeAnchor(timeline: anchorTime, wall: anchorTime, monotonic: 1_000,
                                         bootID: "boot", deviceZoneID: "UTC")
        // 60 s of real elapsed time on the same boot, whatever the wall clock says.
        func clock(wallShift: TimeInterval) -> FlintClock {
            FlintClock(now: { anchorTime.addingTimeInterval(60 + wallShift) }, monotonic: { 1_060 },
                       bootSessionID: { "boot" }, calendar: { .current })
        }
        func rule(legacyUntil: Date? = nil, queueEnd: Date? = nil) -> FlintOpenLimitRule {
            var rule = FlintOpenLimitRule(id: "a", name: "a", opensAllowed: 1, breakLevel: .hardcore)
            var protection = FlintRuleProtection(timeZoneID: "UTC", legacyRightsUntil: legacyUntil)
            protection.timeAnchor = anchor
            if let queueEnd {
                protection.queuedChange = .init(action: .turnOff, baseRevision: 1,
                    window: .init(start: queueEnd.addingTimeInterval(-86_400), end: queueEnd), snapshot: nil, fingerprint: "f")
            }
            rule.protection = protection
            return rule
        }
        func passOnly(_ rule: FlintOpenLimitRule, _ clock: FlintClock) -> Bool {
            FlintOpenCredit.exitCauses(covering: [rule], clock: clock).map(FlintOpenCreditExit.requiresPass) ?? false
        }
        // Wall 6 h ahead, past legacyRightsUntil by wall; trusted time is still inside it,
        // so the arbiter still allows the legacy toggle-off: no pass-only claim.
        let legacy = rule(legacyUntil: anchorTime.addingTimeInterval(3_600))
        XCTAssertFalse(passOnly(legacy, clock(wallShift: 6 * 3_600)))
        XCTAssertFalse(passOnly(legacy, clock(wallShift: 0)))
        // Wall 6 h behind; the queue is due on the trusted timeline: no claim.
        let due = rule(queueEnd: anchorTime.addingTimeInterval(30))
        XCTAssertNil(FlintOpenCredit.exitCauses(covering: [due], clock: clock(wallShift: -6 * 3_600)))
        // Neither jump changes a plain Hardcore claim.
        XCTAssertTrue(passOnly(rule(), clock(wallShift: 6 * 3_600)))
        XCTAssertTrue(passOnly(rule(), clock(wallShift: -6 * 3_600)))
    }

    /// The session and Safari stores must not be swapped: the shield names the kind.
    func testContributorStoresNameEachStoreByItsKind() {
        let schedule = FlintScheduleRule(name: "Work", schedule: FlintSchedule(startHour: 9, endHour: 17))
        let limit = FlintLimitRule(name: "Social", thresholdMinutes: 30)
        let stores = FlintOpenCredit.contributorStores(schedules: [schedule], limits: [limit])
        XCTAssertEqual(stores.map(\.kind), [.session, .safariRestriction, .schedule, .timeLimit])
        XCTAssertEqual(stores.map(\.storeName), ["flint", FlintWebRestrictionLifecycle.legacyStoreName,
                                                 schedule.storeName, limit.storeName])
        XCTAssertNotEqual(FlintWebRestrictionLifecycle.legacyStoreName, "flint")
    }
}
