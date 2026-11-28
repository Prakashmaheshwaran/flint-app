import XCTest
@testable import FlintCore

/// Regression and persistence coverage for `FlintNfcRegistry`.
///
/// These tests exercise custom suites and would fail against the pre-fix implementation where
/// mutators persisted through the static app-group suite while reads used the instance suite.
/// In particular, `testAddRoundTripsInSameSuite` (test 1) catches that regression directly:
/// a record added to a custom-suite registry was previously written to the app-group store and
/// therefore invisible to `get(tokenHex:)` on the same custom-suite instance.
final class FlintNfcRegistryTests: XCTestCase {

    private var suiteNames: [String] = []

    override func tearDown() {
        for suiteName in suiteNames {
            UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName)
        }
        suiteNames.removeAll()
        super.tearDown()
    }

    private func makeSuiteName(_ label: String = #function) -> String {
        let suiteName = "FlintNfcRegistryTests.\(label).\(UUID().uuidString)"
        suiteNames.append(suiteName)
        return suiteName
    }

    private func makeRegistration(
        tokenHex: String = "000102030405060708090a0b0c0d0e0f",
        alias: String = "Bedside tag",
        targetGroupId: String = "group-target",
        durationMinutes: Int = 25,
        breakLevel: FlintNfcBreakLevel = .easy,
        enabled: Bool = true
    ) -> FlintNfcRegistration {
        FlintNfcRegistration(
            tokenHex: tokenHex,
            alias: alias,
            targetGroupId: targetGroupId,
            durationMinutes: durationMinutes,
            breakLevel: breakLevel,
            enabled: enabled
        )
    }

    /// 1. add → get(tokenHex:) returns the record (same suite round-trip).
    /// Regression: before the fix, writes went to the app-group suite so this read came back nil.
    func testAddRoundTripsInSameSuite() throws {
        let suiteName = makeSuiteName()
        guard let registry = FlintNfcRegistry(suiteName: suiteName) else {
            return XCTFail("Could not open the NFC registry suite")
        }

        let registration = makeRegistration()
        _ = try registry.add(registration)

        let loaded = try registry.get(tokenHex: registration.tokenHex)
        XCTAssertEqual(loaded, registration)
    }

    /// 2. reassign persists (new target id visible after re-opening a registry on the same suite).
    func testReassignPersistsAcrossReopen() throws {
        let suiteName = makeSuiteName()
        guard let registry = FlintNfcRegistry(suiteName: suiteName) else {
            return XCTFail("Could not open the NFC registry suite")
        }

        let original = makeRegistration(targetGroupId: "group-a")
        _ = try registry.add(original)
        let replacement = makeRegistration(targetGroupId: "group-b")
        _ = try registry.reassign(tokenHex: original.tokenHex, replacement: replacement)

        guard let reopened = FlintNfcRegistry(suiteName: suiteName) else {
            return XCTFail("Could not re-open the NFC registry suite")
        }
        let loaded = try reopened.get(tokenHex: original.tokenHex)
        XCTAssertEqual(loaded?.targetGroupId, "group-b")
        XCTAssertEqual(loaded, replacement)
    }

    /// 3. setEnabled(false) persists; re-open and confirm.
    func testSetEnabledPersistsAcrossReopen() throws {
        let suiteName = makeSuiteName()
        guard let registry = FlintNfcRegistry(suiteName: suiteName) else {
            return XCTFail("Could not open the NFC registry suite")
        }

        let registration = makeRegistration(enabled: true)
        _ = try registry.add(registration)
        _ = try registry.setEnabled(tokenHex: registration.tokenHex, enabled: false)

        guard let reopened = FlintNfcRegistry(suiteName: suiteName) else {
            return XCTFail("Could not re-open the NFC registry suite")
        }
        let loaded = try reopened.get(tokenHex: registration.tokenHex)
        XCTAssertEqual(loaded?.enabled, false)
    }

    /// 4. remove persists; re-open and confirm absence.
    func testRemovePersistsAcrossReopen() throws {
        let suiteName = makeSuiteName()
        guard let registry = FlintNfcRegistry(suiteName: suiteName) else {
            return XCTFail("Could not open the NFC registry suite")
        }

        let registration = makeRegistration()
        _ = try registry.add(registration)
        XCTAssertTrue(registry.remove(tokenHex: registration.tokenHex))

        guard let reopened = FlintNfcRegistry(suiteName: suiteName) else {
            return XCTFail("Could not re-open the NFC registry suite")
        }
        let loaded = try reopened.get(tokenHex: registration.tokenHex)
        XCTAssertNil(loaded)
        XCTAssertTrue(try reopened.all().isEmpty)
    }

    /// 5. Empty/blank suite name: `UserDefaults(suiteName:)` cannot provide a valid backing store for
    /// an empty suite identifier, so the failable initializer returns nil. This asserts that
    /// documented failure signal (nil = suite unavailable) rather than constructing a broken registry.
    func testEmptySuiteNameReturnsNil() {
        XCTAssertNil(FlintNfcRegistry(suiteName: ""))
        XCTAssertNil(FlintNfcRegistry(suiteName: "   "))
    }

    /// 6. Two different suites are isolated: a record written in suite A is not visible in suite B.
    /// This directly prevents regression of the bug where writes leaked to the app-group suite; with
    /// the fix, each instance persists to its own suite, so A contains the record and B remains empty.
    func testDifferentSuitesAreIsolated() throws {
        let suiteA = makeSuiteName("A")
        let suiteB = makeSuiteName("B")
        guard let registryA = FlintNfcRegistry(suiteName: suiteA),
              let registryB = FlintNfcRegistry(suiteName: suiteB) else {
            return XCTFail("Could not open the NFC registry suites")
        }

        let registration = makeRegistration()
        _ = try registryA.add(registration)

        let loadedA = try registryA.get(tokenHex: registration.tokenHex)
        let loadedB = try registryB.get(tokenHex: registration.tokenHex)
        XCTAssertEqual(loadedA, registration, "suite A must contain its own write")
        XCTAssertNil(loadedB, "suite B must not observe a record written in suite A")
    }
}
