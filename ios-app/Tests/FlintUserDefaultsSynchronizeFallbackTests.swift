import XCTest
@testable import FlintCore

/// iOS 27 returns false from the deprecated `synchronize()` even after a successful App Group
/// write, which previously turned every rule/web/removal-guard read and save into
/// "unavailable". The exemption must stay narrow — only the App Group instance, only on the
/// release that misreports, and only when cfprefsd confirms the App Group domain — so the
/// security-sensitive stores' fail-closed read-back checks still catch a real failure.
final class FlintUserDefaultsSynchronizeFallbackTests: XCTestCase {
    private final class FailingSynchronizeDefaults: UserDefaults {
        override func synchronize() -> Bool { false }
    }

    private final class RecordingSynchronizeDefaults: UserDefaults {
        var flushes = 0
        override func synchronize() -> Bool {
            flushes += 1
            return true
        }
    }

    private static let sessionsKey = "flint.sessions"
    private var cleanups: [(String, UserDefaults)] = []

    override func tearDown() {
        for (name, defaults) in cleanups { defaults.removePersistentDomain(forName: name) }
        cleanups = []
        super.tearDown()
    }

    private func name(_ label: String) -> String {
        "FlintSynchronizeFallbackTests.\(label).\(UUID().uuidString)"
    }

    private func failing(_ label: String) throws -> FailingSynchronizeDefaults {
        let suite = name(label)
        let defaults = try XCTUnwrap(FailingSynchronizeDefaults(suiteName: suite))
        cleanups.append((suite, defaults))
        return defaults
    }

    private func recording(_ label: String) throws -> RecordingSynchronizeDefaults {
        let suite = name(label)
        let defaults = try XCTUnwrap(RecordingSynchronizeDefaults(suiteName: suite))
        cleanups.append((suite, defaults))
        return defaults
    }

    // MARK: The exemption rule

    /// A false flush is resolved only when cfprefsd confirms the App Group domain.
    func testAppGroupInstanceIsExemptOnlyWhenTheDomainFlushIsConfirmed() {
        let version = UserDefaults.flintFalseFlushMajorVersion
        XCTAssertTrue(UserDefaults.flintSynchronizeDecision(
            flush: false, osMajorVersion: version, isAppGroupInstance: true, appGroupFlush: { true }))
        XCTAssertFalse(UserDefaults.flintSynchronizeDecision(
            flush: false, osMajorVersion: version, isAppGroupInstance: true, appGroupFlush: { false }),
            "an unconfirmed domain flush is a real failure and must not be masked")
    }

    /// A missing App Group container (missing entitlement) is a real failure: nothing to exempt.
    func testMissingContainerIsNeverExempted() {
        XCTAssertFalse(UserDefaults.flintSynchronizeDecision(
            flush: false, osMajorVersion: UserDefaults.flintFalseFlushMajorVersion,
            isAppGroupInstance: true, containerAvailable: false, appGroupFlush: { true }))
    }

    /// Older releases keep `synchronize()`'s answer, so pre-iOS-27 behavior is unchanged.
    func testOlderReleaseKeepsTheFailure() {
        XCTAssertFalse(UserDefaults.flintSynchronizeDecision(
            flush: false, osMajorVersion: UserDefaults.flintFalseFlushMajorVersion - 1,
            isAppGroupInstance: true, appGroupFlush: { true }))
    }

    /// Success is authoritative and consulted first, so healthy hosts never need the exemption.
    func testReportedSuccessIsAuthoritative() {
        XCTAssertTrue(UserDefaults.flintSynchronizeDecision(
            flush: true, osMajorVersion: UserDefaults.flintFalseFlushMajorVersion,
            isAppGroupInstance: false, appGroupFlush: { false }))
        XCTAssertTrue(UserDefaults.flintSynchronizeDecision(
            flush: true, osMajorVersion: 16, isAppGroupInstance: false, appGroupFlush: { false }))
    }

    // MARK: Ordinary suites keep their failure

    /// A failing suite without the exemption still reports failure, so the fault-injection
    /// suites keep proving that a real failure surfaces.
    func testFailingSuiteStillReportsAFailedSynchronize() throws {
        let defaults = try failing("plain")
        XCTAssertFalse(defaults.flintSynchronize(), "only the App Group instance is exempted")
    }

    /// A suite cannot buy the exemption by writing a sentinel-looking key into its own domain:
    /// identity decides, not a flag.
    func testSuiteCannotClaimTheExemptionByWritingItself() throws {
        let disguised = try failing("disguised")
        disguised.set(true, forKey: "flint.defaults.appGroup")
        XCTAssertFalse(disguised.flintSynchronize(),
            "a sentinel-looking key in an arbitrary domain never grants the exemption")
    }

    /// A successful flush is attempted exactly once, with no retry loop.
    func testSuccessfulSynchronizeIsNotRetried() throws {
        let defaults = try recording("success")
        XCTAssertTrue(defaults.flintSynchronize())
        XCTAssertEqual(defaults.flushes, 1)
    }

    /// The production confirmation really asks cfprefsd about the App Group domain.
    func testAppGroupDomainIsConfirmedByCfprefsd() throws {
        guard UserDefaults.flintGroup != nil else {
            throw XCTSkip("test host has no App Group container")
        }
        XCTAssertTrue(CFPreferencesAppSynchronize(FlintGroupStore.appGroupID as CFString),
            "an available App Group container must confirm its own domain")
    }

    // MARK: FlintGroupStore adopts the memoized App Group suite

    /// The production store must write the domain `UserDefaults.flintGroup` exposes instead of
    /// opening a second suite object, so the host app and extensions read one domain. Skipped
    /// when this test host has no App Group container.
    func testGroupStoreWritesTheMemoizedAppGroupDomain() throws {
        guard let shared = UserDefaults.flintGroup else {
            throw XCTSkip("test host has no App Group container; sharing cannot be observed")
        }
        let store = try XCTUnwrap(FlintGroupStore(), "the default store must exist when flintGroup does")
        let previous = shared.object(forKey: Self.sessionsKey)
        defer {
            if let previous { shared.set(previous, forKey: Self.sessionsKey) }
            else { shared.removeObject(forKey: Self.sessionsKey) }
        }
        let session = FlintSession(name: "Focus", breakLevel: .easy)
        store.saveSessions([session])
        XCTAssertEqual(store.loadSessions(), [session])
        let raw = try XCTUnwrap(shared.object(forKey: Self.sessionsKey) as? Data,
            "the group store writes the same domain flintGroup exposes")
        XCTAssertEqual(try JSONDecoder().decode([FlintSession].self, from: raw), [session])
    }

    /// Legacy suites flush the proof to defaults. The live indexed path below
    /// must never rely on this projection or modify the host's real quota.
    func testNeverUsedProofReadsBackOnLegacyDefaults() throws {
        let h = try RuleHarness(); defer { h.clean() }
        let defaults = h.defaults
        var env = h.environment
        env.installationEvidence = { true }
        let key = FlintRuleStoreKey.openLimits.neverUsed
        XCTAssertTrue(FlintRuleStoreLock.prepareInitialization(environment: env))
        XCTAssertEqual(defaults.data(forKey: key), FlintRuleInitialization.neverUsedProof)
        XCTAssertEqual(defaults.ruleObject(key) as? Data, FlintRuleInitialization.neverUsedProof)
    }

    /// An explicitly named suite must never be redirected to the App Group domain.
    func testExplicitSuiteNameStillUsesItsOwnDomain() throws {
        let suite = name("explicit")
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        cleanups.append((suite, defaults))
        let before = UserDefaults.flintGroup?.object(forKey: Self.sessionsKey) as? Data
        let store = try XCTUnwrap(FlintGroupStore(suiteName: suite))
        store.saveSessions([])
        XCTAssertNotNil(defaults.object(forKey: Self.sessionsKey), "the named suite receives the write")
        XCTAssertEqual(UserDefaults.flintGroup?.object(forKey: Self.sessionsKey) as? Data, before,
            "a named suite never writes the App Group domain")
    }

    #if DEBUG
    private final class IndexedSuite: UserDefaults, FlintRuleIndexFixture {
        let pairDirectory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        func permits(_ step: FlintSleepPair.Step) -> Bool { true }
    }

    func testUpgradeWritesIndexedNeverUsedProofOverStaleLegacyProjection() throws {
        let h = try RuleHarness(); defer { h.clean() }
        let indexed = try XCTUnwrap(IndexedSuite(suiteName: h.suite))
        try FileManager.default.createDirectory(at: indexed.pairDirectory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: indexed.pairDirectory) }
        var env = h.environment
        env.defaults = indexed
        let key = FlintRuleStoreKey.openLimits.neverUsed
        let stale = Data("legacy".utf8)
        indexed.set(stale, forKey: key)
        XCTAssertEqual(indexed.ruleObject(key) as? Data, stale)
        // Existing sibling evidence routes through per-domain upgrade initialization.
        XCTAssertTrue(indexed.commitRuleValues([FlintProtectionLedger.initializedMarkerKey: 1.0]))
        XCTAssertTrue(FlintRuleStoreLock.prepareInitialization(environment: env))
        let values = try XCTUnwrap(FlintRuleIndex.access(in: indexed.pairDirectory))
        XCTAssertEqual(values[key] as? Data, FlintRuleInitialization.neverUsedProof)
        XCTAssertEqual(values[FlintRuleStoreKey.openLimits.rawValue] as? Data, Data("[]".utf8))
        XCTAssertEqual(indexed.ruleObject(key) as? Data, FlintRuleInitialization.neverUsedProof)
        XCTAssertEqual(indexed.data(forKey: key), stale)
    }

    func testBootlessPolicyInitializesIndexedRulesBeforeReadingScope() throws {
        let h = try RuleHarness(); defer { h.clean() }
        let indexed = try XCTUnwrap(IndexedSuite(suiteName: h.suite))
        try FileManager.default.createDirectory(at: indexed.pairDirectory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: indexed.pairDirectory) }
        var env = h.environment
        env.defaults = indexed
        let clock = FlintClock(now: { h.now }, monotonic: { h.monotonic },
                               bootSessionID: { nil }, calendar: { h.clock.calendar() })
        env.clock = clock
        let ledger = FlintProtectionLedger(directory: h.directory.appendingPathComponent("ledger"),
            clock: clock, initializedMarker: { h.marker }, setInitializedMarker: { h.marker = $0 },
            migrate: { $0.importLegacyPass(.absent, at: $1) })
        env.ledger = { ledger }
        func opens() -> [FlintOpenLimitRule]? {
            FlintDesiredRules.load(FlintOpenLimitRule.self, key: .openLimits, from: indexed,
                at: h.now, migrating: false, recoveryDirectory: h.recoveryDirectory,
                nativeActivities: [], ledgerState: { nil })
        }
        XCTAssertNil(opens())
        var reads = 0
        let controller = FlintEmergencyPassController(environment: .init(
            ledger: { ledger }, clock: clock, scope: { _, instant in
                reads += 1
                XCTAssertNil(instant.bootID)
                let schedules = FlintDesiredRules.load(FlintScheduleRule.self, key: .schedules,
                    from: indexed, at: h.now, migrating: false, recoveryDirectory: h.recoveryDirectory,
                    nativeActivities: [], ledgerState: { nil })
                let limits = FlintDesiredRules.load(FlintLimitRule.self, key: .limits,
                    from: indexed, at: h.now, migrating: false, recoveryDirectory: h.recoveryDirectory,
                    nativeActivities: [], ledgerState: { nil })
                guard schedules?.isEmpty == true, limits?.isEmpty == true, opens()?.isEmpty == true
                else { throw FlintEmergencyPassError.scopeUnavailable }
                return .init(revision: "fresh", sessions: [], rules: [], stores: [])
            }, registerCarrier: { _, _, _ in XCTFail() }, terminate: { _, _ in XCTFail() },
            release: { _ in XCTFail() }, resume: { _, _ in XCTFail() }, emit: { _ in XCTFail() },
            transition: { work in
                FlintRuleStoreLock.withLock(environment: env) { work(); return true } ?? false
            }))
        try controller.prepareOrdinaryPolicy().get()
        XCTAssertEqual(reads, 1)
        XCTAssertTrue(indexed.commitRuleValues([FlintRuleStoreKey.openLimits.rawValue: Data("bad".utf8)]))
        XCTAssertThrowsError(try controller.prepareOrdinaryPolicy().get())
        XCTAssertEqual(reads, 2)
    }
    #endif

    /// Exercise the shared storage path without changing the host's removal preference.
    func testRemovalGuardStoreRoundTripsAndStillFailsLoudly() throws {
        typealias Preference = FlintRemovalGuardPreference
        let enabled = Preference(enabled: true, disclosedAt: Date(timeIntervalSince1970: 1_800_000_000),
                                 disclosureVersion: Preference.currentDisclosureVersion)
        if let shared = UserDefaults.flintGroup {
            XCTAssertTrue(Preference.Store.defaults(forSuite: FlintGroupStore.appGroupID) === shared)
        }
        #if DEBUG
        // Restoring a UserDefaults key would leave the indexed preference enabled.
        let suite = name("removal-index")
        let indexed = try XCTUnwrap(IndexedSuite(suiteName: suite))
        cleanups.append((suite, indexed))
        try FileManager.default.createDirectory(at: indexed.pairDirectory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: indexed.pairDirectory) }
        let store = Preference.Store(defaults: indexed)
        #else
        let store = Preference.Store(defaults: try recording("removal"))
        #endif
        try store.save(enabled)
        XCTAssertEqual(store.load(), .value(enabled, currentDisclosureVersion: Preference.currentDisclosureVersion))
        XCTAssertTrue(store.load().captureForNewCommitment)

        let unflushed = Preference.Store(defaults: try failing("removal-plain"))
        XCTAssertEqual(unflushed.load(), .unavailable, "without the exemption a read is unavailable")
        XCTAssertThrowsError(try unflushed.save(enabled)) {
            XCTAssertEqual($0 as? Preference.Error, .unavailable)
        }
    }
}
