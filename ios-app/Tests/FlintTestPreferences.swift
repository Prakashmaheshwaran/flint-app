import XCTest

/// The simulator retains a preferences source for each domain. Hundreds of new domains in
/// one process can prevent later fixtures from flushing. Reuse only after a verified wipe.
final class FlintTestPreferences {
    private static let prefix = "flint.tests.fixture.\(UUID().uuidString)"
    private static let lock = NSLock()
    private static var active = Set<Int>()
    private let slot: Int
    private let name: String
    let defaults: UserDefaults
    private var finished = false

    init() {
        Self.lock.lock()
        var index = 0
        while Self.active.contains(index) { index += 1 }
        Self.active.insert(index)
        Self.lock.unlock()
        slot = index
        name = "\(Self.prefix).\(index)"
        defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        XCTAssertTrue(defaults.synchronize(), "Preferences fixture must start with a writable, empty domain")
    }

    func finish() {
        Self.lock.lock()
        defer { Self.lock.unlock() }
        guard !finished else { return }
        finished = true
        defaults.removePersistentDomain(forName: name)
        guard defaults.synchronize() else {
            XCTFail("Preferences fixture was not flushed. This slot will not be reused.")
            return
        }
        Self.active.remove(slot)
    }
}

final class FlintTestPreferencesTests: XCTestCase {
    func testOverlappingFixturesNeverShareAKeyAndReturningALeaseClearsValues() {
        let first = FlintTestPreferences()
        let other = FlintTestPreferences()
        defer { other.finish() }
        first.defaults.set("first", forKey: "fixture-only")
        XCTAssertNil(other.defaults.object(forKey: "fixture-only"))
        other.defaults.set("other", forKey: "fixture-only")
        first.finish()
        let fresh = FlintTestPreferences()
        defer { fresh.finish() }
        XCTAssertNil(fresh.defaults.object(forKey: "fixture-only"))
        fresh.defaults.set("fresh", forKey: "fixture-only")
        first.finish()
        XCTAssertEqual(fresh.defaults.string(forKey: "fixture-only"), "fresh")
        XCTAssertEqual(other.defaults.string(forKey: "fixture-only"), "other")
    }
}
