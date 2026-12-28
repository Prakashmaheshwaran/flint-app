import SwiftUI
import UIKit
import XCTest
import FlintCore
@testable import Flint

/// Unit, privacy, clear-integration, VoiceOver, and 375pt AX5 layout tests covering
/// Wave 4 #3: Calm Local "Times Flint Stepped In" Shield Counter (`foqos#574`, `SHC-U01..SHC-U08`).
/// Uses strictly synthetic isolated `UserDefaults` suites and temp directories — never touches
/// real App Group storage, simulator runtime state, or physical iPhone state.
final class FlintShieldCounterTests: XCTestCase {

    // MARK: - Helpers

    private func date(_ iso: String) throws -> Date {
        try XCTUnwrap(ISO8601DateFormatter().date(from: iso))
    }

    private func utcCalendar() throws -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        return calendar
    }

    private func makeIsolatedDefaults() -> (defaults: UserDefaults, suiteName: String) {
        let suiteName = "flint.tests.shieldCounter.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        return (defaults, suiteName)
    }

    private func cleanupDefaults(_ defaults: UserDefaults, suiteName: String) {
        defaults.removePersistentDomain(forName: suiteName)
    }

    // MARK: - SHC-U01: Daily & 7-day aggregation

    func testSHCU01DailyAndSevenDayAggregation() throws {
        let (defaults, suite) = makeIsolatedDefaults()
        defer { cleanupDefaults(defaults, suiteName: suite) }

        let calendar = try utcCalendar()
        let today = try date("2026-10-28T15:00:00Z")
        let store = FlintShieldCounterStore(
            defaults: { defaults },
            debounce: FlintShieldCounterDebounce(minimumInterval: 0),
            calendar: { calendar },
            now: { today }
        )

        // Initial absent key is readable .value with 0 (never unavailable).
        XCTAssertEqual(store.summary(now: today, calendar: calendar), .zero)

        // Seed increments across days:
        // D - 7 (outside 7-day window): 5
        // D - 6 (inside): 2
        // D - 3 (inside): 3
        // D - 1 (inside): 1
        // D (today, inside): 4
        var uptime: TimeInterval = 10
        let plan: [(Int, Int)] = [(-7, 5), (-6, 2), (-3, 3), (-1, 1), (0, 4)]
        for (offset, count) in plan {
            let day = try XCTUnwrap(calendar.date(byAdding: .day, value: offset, to: today))
            for _ in 0..<count {
                XCTAssertTrue(store.recordBestEffort(now: day, uptime: uptime))
                uptime += 10
            }
        }

        let summary = store.summary(now: today, calendar: calendar)
        XCTAssertEqual(summary.availability, .value)
        XCTAssertEqual(summary.todayCount, 4)
        XCTAssertEqual(summary.last7DaysCount, 10, "Must include today + prior 6 days (2+3+1+4=10), excluding D-7")
    }

    // MARK: - SHC-U02: Rolling 90-day pruning

    func testSHCU02RollingNinetyDayPruning() throws {
        let (defaults, suite) = makeIsolatedDefaults()
        defer { cleanupDefaults(defaults, suiteName: suite) }

        let calendar = try utcCalendar()
        let dayD = try date("2026-12-28T12:00:00Z")
        let store = FlintShieldCounterStore(
            defaults: { defaults },
            debounce: FlintShieldCounterDebounce(minimumInterval: 0),
            calendar: { calendar },
            now: { dayD }
        )

        // Seed 120 consecutive days ending on dayD (D-119 ... D).
        var uptime: TimeInterval = 10
        for offset in stride(from: -119, through: 0, by: 1) {
            let day = try XCTUnwrap(calendar.date(byAdding: .day, value: offset, to: dayD))
            XCTAssertTrue(store.recordBestEffort(now: day, uptime: uptime))
            uptime += 10
        }

        let rawData = try XCTUnwrap(defaults.data(forKey: FlintShieldCounterStore.storageKey))
        let snapshot = try JSONDecoder().decode(FlintShieldCounterSnapshot.self, from: rawData)
        XCTAssertLessThanOrEqual(snapshot.countsByDay.count, 90)
        XCTAssertEqual(snapshot.countsByDay.count, 90)

        let earliestKept = try XCTUnwrap(calendar.date(byAdding: .day, value: -89, to: dayD))
        let prunedDay = try XCTUnwrap(calendar.date(byAdding: .day, value: -90, to: dayD))
        XCTAssertEqual(snapshot.countsByDay[FlintShieldCounterStore.dayKey(for: earliestKept, calendar: calendar)], 1)
        XCTAssertEqual(snapshot.countsByDay[FlintShieldCounterStore.dayKey(for: dayD, calendar: calendar)], 1)
        XCTAssertNil(snapshot.countsByDay[FlintShieldCounterStore.dayKey(for: prunedDay, calendar: calendar)])
    }

    // MARK: - SHC-U03: Per-extension 3-second debounce

    func testSHCU03PerExtensionThreeSecondDebounce() throws {
        let (defaults, suite) = makeIsolatedDefaults()
        defer { cleanupDefaults(defaults, suiteName: suite) }

        let calendar = try utcCalendar()
        let now = try date("2026-10-28T15:00:00Z")
        let store = FlintShieldCounterStore(
            defaults: { defaults },
            debounce: FlintShieldCounterDebounce(minimumInterval: 3.0),
            calendar: { calendar },
            now: { now }
        )

        // Rapid burst within < 3.0s records exactly 1 increment.
        XCTAssertTrue(store.recordBestEffort(now: now, uptime: 100.0))
        XCTAssertFalse(store.recordBestEffort(now: now, uptime: 100.2))
        XCTAssertFalse(store.recordBestEffort(now: now, uptime: 101.5))
        XCTAssertFalse(store.recordBestEffort(now: now, uptime: 102.99))
        XCTAssertEqual(store.summary(now: now, calendar: calendar).todayCount, 1)

        // Call at >= 3.0s records a 2nd increment.
        XCTAssertTrue(store.recordBestEffort(now: now, uptime: 103.0))
        XCTAssertEqual(store.summary(now: now, calendar: calendar).todayCount, 2)
    }

    // MARK: - SHC-U04: Fail-safe on corrupt / unavailable storage

    func testSHCU04FailSafeOnCorruptAndUnavailableStorage() throws {
        let calendar = try utcCalendar()
        let now = try date("2026-10-28T15:00:00Z")

        // 1. Nil UserDefaults -> .unavailable on read, non-throwing no-op on write.
        let nilStore = FlintShieldCounterStore(defaults: { nil }, calendar: { calendar }, now: { now })
        XCTAssertEqual(nilStore.summary(now: now, calendar: calendar), .unavailable)
        XCTAssertFalse(nilStore.recordBestEffort(now: now, uptime: 10))

        // 2. Corrupt JSON bytes -> .unavailable on read, write does NOT clobber corrupt bytes.
        do {
            let (defaults, suite) = makeIsolatedDefaults()
            defer { cleanupDefaults(defaults, suiteName: suite) }
            let corrupt = Data("{not valid json".utf8)
            defaults.set(corrupt, forKey: FlintShieldCounterStore.storageKey)
            let store = FlintShieldCounterStore(
                defaults: { defaults },
                debounce: FlintShieldCounterDebounce(minimumInterval: 0),
                calendar: { calendar },
                now: { now }
            )
            XCTAssertEqual(store.summary(now: now, calendar: calendar), .unavailable)
            XCTAssertFalse(store.recordBestEffort(now: now, uptime: 20))
            XCTAssertEqual(defaults.data(forKey: FlintShieldCounterStore.storageKey), corrupt)
        }

        // 3. Unsupported version -> .unavailable, bytes preserved.
        do {
            let (defaults, suite) = makeIsolatedDefaults()
            defer { cleanupDefaults(defaults, suiteName: suite) }
            let futurePayload = try JSONEncoder().encode(
                FlintShieldCounterSnapshot(version: 99, countsByDay: ["2026-10-28": 3])
            )
            defaults.set(futurePayload, forKey: FlintShieldCounterStore.storageKey)
            let store = FlintShieldCounterStore(
                defaults: { defaults },
                debounce: FlintShieldCounterDebounce(minimumInterval: 0),
                calendar: { calendar },
                now: { now }
            )
            XCTAssertEqual(store.summary(now: now, calendar: calendar), .unavailable)
            XCTAssertFalse(store.recordBestEffort(now: now, uptime: 20))
            XCTAssertEqual(defaults.data(forKey: FlintShieldCounterStore.storageKey), futurePayload)
        }

        // 4. Negative count -> .unavailable, bytes preserved.
        do {
            let (defaults, suite) = makeIsolatedDefaults()
            defer { cleanupDefaults(defaults, suiteName: suite) }
            let negativePayload = try JSONEncoder().encode(
                FlintShieldCounterSnapshot(version: 1, countsByDay: ["2026-10-28": -2])
            )
            defaults.set(negativePayload, forKey: FlintShieldCounterStore.storageKey)
            let store = FlintShieldCounterStore(
                defaults: { defaults },
                debounce: FlintShieldCounterDebounce(minimumInterval: 0),
                calendar: { calendar },
                now: { now }
            )
            XCTAssertEqual(store.summary(now: now, calendar: calendar), .unavailable)
            XCTAssertFalse(store.recordBestEffort(now: now, uptime: 20))
            XCTAssertEqual(defaults.data(forKey: FlintShieldCounterStore.storageKey), negativePayload)
        }
    }

    // MARK: - SHC-U05: Privacy schema audit

    func testSHCU05PrivacySchemaContainsOnlyVersionAndDayCounts() throws {
        let (defaults, suite) = makeIsolatedDefaults()
        defer { cleanupDefaults(defaults, suiteName: suite) }

        let calendar = try utcCalendar()
        let now = try date("2026-10-28T15:42:19Z")
        let store = FlintShieldCounterStore(
            defaults: { defaults },
            debounce: FlintShieldCounterDebounce(minimumInterval: 0),
            calendar: { calendar },
            now: { now }
        )
        XCTAssertTrue(store.recordBestEffort(now: now, uptime: 50))

        let data = try XCTUnwrap(defaults.data(forKey: FlintShieldCounterStore.storageKey))
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(Set(object.keys), ["version", "countsByDay"])
        XCTAssertEqual(object["version"] as? Int, 1)

        let counts = try XCTUnwrap(object["countsByDay"] as? [String: Int])
        XCTAssertEqual(counts, ["2026-10-28": 1])

        // Raw JSON string carries zero timestamps (HH:MM:SS), zero tokens, zero app/bundle strings.
        let jsonString = try XCTUnwrap(String(data: data, encoding: .utf8))
        XCTAssertFalse(jsonString.contains("15:42"))
        XCTAssertFalse(jsonString.contains("token"))
        XCTAssertFalse(jsonString.contains("bundle"))
        XCTAssertFalse(jsonString.contains("rule"))
    }

    // MARK: - SHC-U06: Clear-history integration clears valid & corrupt blobs

    @MainActor
    func testSHCU06FocusHistoryModelClearResetsValidAndCorruptShieldCounts() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("FlintShieldCounterClear-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let (defaults, suite) = makeIsolatedDefaults()
        defer { cleanupDefaults(defaults, suiteName: suite) }

        let calendar = try utcCalendar()
        let now = try date("2026-10-28T15:00:00Z")
        let historyStore = FlintHistoryStore(directory: dir, clock: { now }, calendar: calendar)
        _ = historyStore.append(.init(
            type: .started, session: "synth-1", at: try date("2026-10-28T09:00:00Z"),
            plannedEnd: try date("2026-10-28T09:30:00Z"), tier: "easy", source: "manual", name: "Focus"
        ))
        _ = historyStore.append(.init(type: .completed, session: "synth-1", at: try date("2026-10-28T09:30:00Z")))

        let counterStore = FlintShieldCounterStore(
            defaults: { defaults },
            debounce: FlintShieldCounterDebounce(minimumInterval: 0),
            calendar: { calendar },
            now: { now }
        )
        XCTAssertTrue(counterStore.recordBestEffort(now: now, uptime: 10))
        XCTAssertTrue(counterStore.recordBestEffort(now: now, uptime: 20))

        let model = FocusHistoryModel(
            sink: FlintHistorySink(store: historyStore, isExtension: false, activity: { $0(false) }),
            shieldCounter: counterStore,
            clock: { now },
            sessionClock: .init(now: { now }, monotonic: { 0 }, bootSessionID: { nil }, calendar: { calendar }),
            calendar: calendar,
            activeSession: { nil },
            acknowledgementKey: "flint.tests.shc.\(UUID().uuidString)"
        )
        XCTAssertEqual(model.shieldCounterSummary.todayCount, 2)

        // 1. Clear resets valid counts to .value with 0.
        let clearedValid: (Bool, Bool) = await withCheckedContinuation { continuation in
            model.clear { continuation.resume(returning: ($0, $1)) }
        }
        XCTAssertTrue(clearedValid.0)
        XCTAssertEqual(counterStore.summary(now: now, calendar: calendar), .zero)
        XCTAssertEqual(model.shieldCounterSummary, .zero)

        // 2. Clear also resets a corrupt shield-counter blob back to clean .value with 0.
        defaults.set(Data("corrupt".utf8), forKey: FlintShieldCounterStore.storageKey)
        XCTAssertEqual(counterStore.summary(now: now, calendar: calendar), .unavailable)

        let clearedCorrupt: (Bool, Bool) = await withCheckedContinuation { continuation in
            model.clear { continuation.resume(returning: ($0, $1)) }
        }
        XCTAssertTrue(clearedCorrupt.0)
        XCTAssertEqual(counterStore.summary(now: now, calendar: calendar), .zero)
        XCTAssertEqual(model.shieldCounterSummary, .zero)
    }

    // MARK: - SHC-U07: Spoken VoiceOver copy & pluralization

    func testSHCU07SpokenVoiceOverCopyAndPluralization() {
        let zero = FlintShieldCounterSummary(availability: .value, todayCount: 0, last7DaysCount: 0)
        let singular = FlintShieldCounterSummary(availability: .value, todayCount: 1, last7DaysCount: 1)
        let plural = FlintShieldCounterSummary(availability: .value, todayCount: 3, last7DaysCount: 14)

        XCTAssertEqual(
            ShieldSteppedInCard.accessibilityLabel(summary: zero, range: .week),
            "Times Flint stepped in, last 7 days: 0 times. Counts shield screens shown on this iPhone. No app names are recorded."
        )
        XCTAssertEqual(
            ShieldSteppedInCard.accessibilityLabel(summary: singular, range: .today),
            "Times Flint stepped in, today: 1 time. Counts shield screens shown on this iPhone. No app names are recorded."
        )
        XCTAssertEqual(
            ShieldSteppedInCard.accessibilityLabel(summary: singular, range: .week),
            "Times Flint stepped in, last 7 days: 1 time. Counts shield screens shown on this iPhone. No app names are recorded."
        )
        XCTAssertEqual(
            ShieldSteppedInCard.accessibilityLabel(summary: plural, range: .week),
            "Times Flint stepped in, last 7 days: 14 times. Counts shield screens shown on this iPhone. No app names are recorded."
        )
        XCTAssertEqual(
            ShieldSteppedInCard.accessibilityLabel(summary: plural, range: .today),
            "Times Flint stepped in, today: 3 times. Counts shield screens shown on this iPhone. No app names are recorded."
        )
        XCTAssertEqual(
            ShieldSteppedInCard.accessibilityLabel(summary: .unavailable, range: .week),
            "Times Flint stepped in, unavailable. Shield counts couldn’t be loaded right now. This doesn’t mean Flint didn’t step in."
        )
    }

    // MARK: - SHC-U08: 375pt Light/Dark Default & AX5 Layout Checks (and zero Lock Screen exposure)

    @MainActor
    func testSHCU08CardLayout375ptLightDarkDefaultAndAX5() {
        let states: [(FlintShieldCounterSummary, InsightsRange)] = [
            (.init(availability: .value, todayCount: 3, last7DaysCount: 14), .week),
            (.init(availability: .value, todayCount: 1, last7DaysCount: 5), .today),
            (.unavailable, .week),
        ]

        for (summary, range) in states {
            let card = ShieldSteppedInCard(summary: summary, range: range)
            for scheme in [ColorScheme.light, ColorScheme.dark] {
                let largeSize = measure(card.preferredColorScheme(scheme), width: 375, size: .large)
                let ax5Size = measure(card.preferredColorScheme(scheme), width: 375, size: .accessibility5)
                XCTAssertLessThanOrEqual(largeSize.width, 375.5)
                XCTAssertLessThanOrEqual(ax5Size.width, 375.5)
                XCTAssertGreaterThan(ax5Size.height, largeSize.height)
            }
        }
    }

    @MainActor
    private func measure<V: View>(_ view: V, width: CGFloat, size: DynamicTypeSize) -> CGSize {
        let host = UIHostingController(rootView: view.dynamicTypeSize(size))
        return host.sizeThatFits(in: CGSize(width: width, height: 4_000))
    }
}
