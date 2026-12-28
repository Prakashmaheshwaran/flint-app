import XCTest
import DeviceActivity
@testable import FlintCore

final class FlintRetainedProtectionTests: XCTestCase {
    private let end = Date(timeIntervalSinceReferenceDate: 12345)

    func testSuccessfulButUnobservedCallsPinTheFirstFiniteEnd() throws {
        try withDefaults { defaults in
            for hideSchedule in [false, true] {
                let center = FakeActivityCenter()
                center.hideAccepted = !hideSchedule
                let name = "flint.rule.unobserved.\(hideSchedule)"
                if hideSchedule { center.hiddenSchedules = [name] }
                var request = activity(name)
                var cleared: [String] = []
                let first = reconcile(request, center, defaults, at: end.addingTimeInterval(-60)) { cleared.append($0) }
                XCTAssertEqual(first.armed, 1)
                XCTAssertEqual(first.observed, 0)
                XCTAssertTrue(cleared.isEmpty)
                XCTAssertEqual(receipts(defaults)[name]?.endsAt, end)
                request.retainedUntil = end.addingTimeInterval(86400)
                let later = reconcile(request, center, defaults, at: end.addingTimeInterval(1)) { cleared.append($0) }
                XCTAssertEqual(later.observed, 0)
                XCTAssertEqual(cleared, [name])
                XCTAssertEqual(later.failures.count, 1, "one row combines observation and cleanup failures")
                XCTAssertEqual(receipts(defaults)[name]?.endsAt, end)
                XCTAssertEqual(receipts(defaults)[name]?.cleared, true)
            }
        }
    }

    func testLateSuccessfulRepairClearsTheExpiredStoreBeforeDiscardingItsReceipt() throws {
        try withDefaults { defaults in
            let center = FakeActivityCenter()
            let name = "flint.rule.late"
            let request = activity(name)
            center.refused = [name]
            _ = reconcile(request, center, defaults, at: end.addingTimeInterval(-60)) { _ in XCTFail() }
            center.refused = []
            var cleared: [String] = []
            let report = reconcile(request, center, defaults, at: end.addingTimeInterval(60)) {
                XCTAssertEqual(self.receipts(defaults)[name]?.endsAt, self.end,
                               "clear the stale store before losing its old bound")
                cleared.append($0)
            }
            XCTAssertEqual(report.observed, 1)
            XCTAssertEqual(cleared, [name])
            XCTAssertNil(receipts(defaults)[name])
            XCTAssertTrue(report.failures.contains { $0.reason.contains("before registration recovered") })
            _ = reconcile(request, center, defaults, at: end.addingTimeInterval(120)) { _ in XCTFail("already cleared") }
        }
    }

    func testSuccessfulRepairBeforeExpiryCanRelyOnItsObservedNativeEnd() throws {
        try withDefaults { defaults in
            let center = FakeActivityCenter()
            let request = activity("flint.rule.early")
            center.refused = [request.name]
            _ = reconcile(request, center, defaults, at: end.addingTimeInterval(-120)) { _ in XCTFail() }
            center.refused = []
            let report = reconcile(request, center, defaults, at: end.addingTimeInterval(-60)) { _ in XCTFail() }
            XCTAssertEqual(report.observed, 1)
            XCTAssertNil(receipts(defaults)[request.name])
        }
    }

    func testRepairOfEditedWindowContainingNowKeepsItsCurrentShield() throws {
        try withDefaults { defaults in
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
            let now = try XCTUnwrap(calendar.date(from: .init(year: 2026, month: 10, day: 28, hour: 12)))
            let oldEnd = now.addingTimeInterval(-3600)
            let name = "flint.rule.editedActive"
            let center = FakeActivityCenter()
            var request = FlintActivityRegistration(name: name,
                schedule: .init(intervalStart: .init(hour: 9), intervalEnd: .init(hour: 11), repeats: true),
                retainedUntil: oldEnd)
            center.refused = [name]
            _ = reconcile(request, center, defaults, at: oldEnd.addingTimeInterval(-60)) { _ in XCTFail() }
            request = .init(name: name,
                schedule: .init(intervalStart: .init(hour: 10), intervalEnd: .init(hour: 17), repeats: true),
                retainedUntil: FlintRetainedProtection.windowEnd(startHour: 10, startMinute: 0,
                    endHour: 17, endMinute: 0, now: now, calendar: calendar))
            XCTAssertGreaterThan(try XCTUnwrap(request.retainedUntil), now)
            center.refused = []
            let report = reconcile(request, center, defaults, at: now) { _ in
                XCTFail("the repaired, now-active window should keep shielding")
            }
            XCTAssertEqual(report.observed, 1)
            XCTAssertTrue(report.failures.isEmpty)
            XCTAssertNil(receipts(defaults)[name], "its observed current end supersedes the old receipt")
        }
    }

    func testRefusedReplacementWithSurvivingEndPreservesLastGoodShield() throws {
        try withDefaults { defaults in
            let center = FakeActivityCenter()
            var request = activity("flint.limit.survives")
            XCTAssertTrue(FlintRetainedProtection.save([request.name: .init(endsAt: end, cleared: false)],
                prefix: "flint.limit.", to: defaults))
            center.held[.init(request.name)] = request
            request.configurationChanged = true
            center.refused = [request.name]
            let report = FlintActivityRegistration.reconcile([request], prefix: "flint.limit.", enabled: 1,
                validationFailures: [], center: center, defaults: defaults, now: end.addingTimeInterval(60),
                onRemove: { _ in XCTFail("an observed last-good native end still bounds this store") })
            XCTAssertEqual(report.observed, 0)
            XCTAssertEqual(receipts(defaults)[request.name]?.cleared, false)
        }
    }

    func testUnavailableReceiptsClearUnboundedFiniteStoresWithoutRepinningOrOverwriting() throws {
        try withDefaults { defaults in
            let unreadable: [Any] = [Data("{partial".utf8), "wrong type"]
            for value in unreadable {
                defaults.set(value, forKey: FlintRetainedProtection.key)
                XCTAssertEqual(FlintRetainedProtection.load(from: defaults), .unavailable)
                let center = FakeActivityCenter()
                center.hideAccepted = true
                var request = activity("flint.rule.corrupt")
                var cleared: [String] = []
                for day in 0...1 {
                    request.retainedUntil = end.addingTimeInterval(Double(day + 1) * 86400)
                    let report = reconcile(request, center, defaults, at: end.addingTimeInterval(Double(day) * 86400)) {
                        cleared.append($0)
                    }
                    XCTAssertTrue(report.failures.contains { $0.reason.contains("deadline is unavailable") })
                    XCTAssertEqual(FlintRetainedProtection.load(from: defaults), .unavailable)
                }
                XCTAssertEqual(cleared, [request.name, request.name])
                XCTAssertFalse(FlintRetainedProtection.save([request.name: .init(endsAt: end, cleared: false)],
                    prefix: "flint.rule.", to: defaults))
                if let data = value as? Data { XCTAssertEqual(defaults.data(forKey: FlintRetainedProtection.key), data) }
                else { XCTAssertEqual(defaults.string(forKey: FlintRetainedProtection.key), value as? String) }
            }
        }
    }

    func testMissingStoreAndLegacyReceiptDecodeRemainDistinctFromUnavailable() throws {
        try withDefaults { defaults in
            XCTAssertEqual(FlintRetainedProtection.load(from: defaults), .available([:]))
            XCTAssertEqual(FlintRetainedProtection.load(from: nil), .unavailable)
            defaults.set(Data("{\"flint.rule.legacy\":{\"endsAt\":12345,\"cleared\":false}}".utf8),
                         forKey: FlintRetainedProtection.key)
            XCTAssertEqual(receipts(defaults)["flint.rule.legacy"], .init(endsAt: end, cleared: false))
        }
    }

    func testLayerScopedSavesMergeLatestOtherLayerReceiptsAndPruneOnlyTheirOwn() throws {
        try withDefaults { defaults in
            let schedule = ["flint.rule.keep": FlintRetainedProtection.Receipt(endsAt: end, cleared: false)]
            let limit = ["flint.limit.keep": FlintRetainedProtection.Receipt(endsAt: end, cleared: false)]
            // Both layers may have taken their snapshots before either writes.
            XCTAssertTrue(FlintRetainedProtection.save(schedule, prefix: "flint.rule.", to: defaults))
            XCTAssertTrue(FlintRetainedProtection.save(limit, prefix: "flint.limit.", to: defaults))
            XCTAssertEqual(Set(receipts(defaults).keys), ["flint.rule.keep", "flint.limit.keep"])
            XCTAssertTrue(FlintRetainedProtection.save([:], prefix: "flint.rule.", to: defaults))
            XCTAssertEqual(receipts(defaults), limit)
        }
    }

    func testConcurrentLayerWritesCannotDropOneAnothersReceipts() throws {
        try withDefaults { defaults in
            DispatchQueue.concurrentPerform(iterations: 40) { index in
                let prefix = index.isMultiple(of: 2) ? "flint.rule." : "flint.limit."
                XCTAssertTrue(FlintRetainedProtection.save([prefix + "keep": .init(endsAt: self.end, cleared: false)],
                    prefix: prefix, to: defaults))
            }
            XCTAssertEqual(Set(receipts(defaults).keys), ["flint.rule.keep", "flint.limit.keep"])
        }
    }

    func testRemovingCauseClearsItsRetainedStoreEvenWhenNativeActivityAlreadyVanished() throws {
        try withDefaults { defaults in
            let name = "flint.rule.removed"
            XCTAssertTrue(FlintRetainedProtection.save([name: .init(endsAt: end, cleared: false)],
                prefix: "flint.rule.", to: defaults))
            let center = FakeActivityCenter()
            var cleared: [String] = []
            _ = FlintActivityRegistration.reconcile([], prefix: "flint.rule.", enabled: 0,
                validationFailures: [], center: center, defaults: defaults, onRemove: { cleared.append($0) })
            XCTAssertEqual(cleared, [name])
            XCTAssertTrue(center.stops.isEmpty)
            XCTAssertTrue(receipts(defaults).isEmpty)
        }
    }

    func testReceiptBecomingUnreadableDuringRegistrationCannotLeaveANewUnsavedBound() throws {
        try withDefaults { defaults in
            let center = FakeActivityCenter()
            center.hideAccepted = true
            let corrupt = Data("{partial".utf8)
            center.onStart = { _ in defaults.set(corrupt, forKey: FlintRetainedProtection.key) }
            let request = activity("flint.rule.writeRace")
            var cleared: [String] = []
            let report = reconcile(request, center, defaults, at: end.addingTimeInterval(-60)) { cleared.append($0) }
            XCTAssertEqual(cleared, [request.name])
            XCTAssertEqual(defaults.data(forKey: FlintRetainedProtection.key), corrupt)
            XCTAssertTrue(report.failures.contains { $0.reason.contains("could not be saved") })
        }
    }

    func testSchedulesControllerReloadUsesCurrentOccurrenceOrNowAsRetainedUntilNeverFuturePreview() throws {
        let h = try RuleHarness(); defer { h.clean() }
        // Install an enabled 09:00-17:00 schedule outside its active window (18:00 UTC).
        // `previewWindow` would be tomorrow 17:00, which must never be used as `retainedUntil`.
        h.now = ISO8601DateFormatter().date(from: "2026-10-28T18:00:00Z")!
        let rule = h.install(h.schedule(tier: .hardcore))
        XCTAssertNil(rule.protection?.occurrence)
        h.center.held.removeAll()
        let controller = FlintSchedulesController(environment: h.environment)

        // 1. Late recovery with a pre-existing expired receipt (17:00) outside any active window:
        //    must clear the stranded shield before dropping the receipt.
        let expiredEnd = ISO8601DateFormatter().date(from: "2026-10-28T17:00:00Z")!
        XCTAssertTrue(FlintRetainedProtection.save([rule.monitorName: .init(endsAt: expiredEnd, cleared: false)],
            prefix: "flint.rule.", to: h.defaults))
        h.cleared.removeAll()
        _ = controller.reload()
        XCTAssertTrue(h.cleared.contains(rule.storeName),
            "late reload outside an active window must clear the expired retained shield, not strand it until tomorrow's previewWindow")
        XCTAssertTrue(h.reports["schedules"]?.failures.contains { $0.reason.contains("before registration recovered") } == true)

        // 2. Refused reload outside any active window with no prior receipt:
        //    must pin `now` (and clear immediately) rather than tomorrow's 17:00 previewWindow.
        h.center.held.removeAll()
        h.center.refused = [rule.monitorName]
        h.cleared.removeAll()
        _ = controller.reload()
        XCTAssertEqual(receipts(h.defaults)[rule.monitorName]?.endsAt, h.now)
        XCTAssertEqual(receipts(h.defaults)[rule.monitorName]?.cleared, true)
        XCTAssertTrue(h.cleared.contains(rule.storeName))
    }

    func testRetainedScheduleShieldResistsSameBootWallJumpAndClearsAtTrustedEnd() throws {
        // Repro A: recurring and one-shot active Hardcore schedules with refused reload + forward wall jump.
        for isOneShot in [false, true] {
            let h = try RuleHarness(); defer { h.clean() }
            h.now = ISO8601DateFormatter().date(from: "2026-10-28T12:00:00Z")!
            var seed = h.schedule(tier: .hardcore) // 09:00-17:00 UTC
            if isOneShot {
                seed.id = "oneshot"
                seed.oneShot = .init(
                    start: ISO8601DateFormatter().date(from: "2026-10-28T09:00:00Z")!,
                    end: ISO8601DateFormatter().date(from: "2026-10-28T17:00:00Z")!
                )
            }
            let rule = h.install(seed)
            let expectedEnd = ISO8601DateFormatter().date(from: "2026-10-28T17:00:00Z")!
            let controller = FlintSchedulesController(environment: h.environment)

            // Refused reload pins trusted occurrence end without clearing active shield.
            h.center.held.removeAll()
            h.center.refused = [rule.monitorName]
            h.cleared.removeAll()
            _ = controller.reload()
            XCTAssertTrue(h.cleared.isEmpty, "active schedule must not clear at 12:00 (oneShot=\(isOneShot))")
            XCTAssertEqual(receipts(h.defaults)[rule.monitorName], .init(endsAt: expectedEnd, cleared: false))

            // Same-boot forward wall jump past 17:00 (no monotonic advance) must not clear retained shield.
            h.now = ISO8601DateFormatter().date(from: "2026-10-28T18:00:00Z")!
            _ = controller.reload()
            XCTAssertTrue(h.cleared.isEmpty, "same-boot wall jump must not wipe active schedule shield (oneShot=\(isOneShot))")
            XCTAssertEqual(receipts(h.defaults)[rule.monitorName], .init(endsAt: expectedEnd, cleared: false))

            // Recovering registration while wall clock is still jumped must also keep the shield.
            h.center.refused = []
            _ = controller.reload()
            XCTAssertTrue(h.cleared.isEmpty, "recovering registration during wall jump must not wipe active shield (oneShot=\(isOneShot))")
            XCTAssertNil(receipts(h.defaults)[rule.monitorName])

            // Refusing again while wall clock is already jumped must pin trusted end (17:00), not display end (23:00).
            h.center.held.removeAll()
            h.center.refused = [rule.monitorName]
            _ = controller.reload()
            XCTAssertTrue(h.cleared.isEmpty)
            XCTAssertEqual(receipts(h.defaults)[rule.monitorName], .init(endsAt: expectedEnd, cleared: false))

            // Genuine 5h monotonic advance reaches trusted 17:00 end and clears cleanly.
            h.advance(5 * 3600)
            _ = controller.reload()
            XCTAssertTrue(h.cleared.contains(rule.storeName), "genuine trusted end must clear retained shield (oneShot=\(isOneShot))")
            if !isOneShot {
                XCTAssertEqual(receipts(h.defaults)[rule.monitorName], .init(endsAt: expectedEnd, cleared: true))
            }
        }
    }

    func testRetainedDailyTimeLimitResistsSameBootWallJumpAndClearsAtTrustedMidnight() throws {
        // Repro B: exhausted Hardcore Daily Time Limit + refused reload + same-boot +13h wall jump.
        let h = try RuleHarness(); defer { h.clean() }
        h.now = ISO8601DateFormatter().date(from: "2026-10-28T12:00:00Z")!
        var seed = FlintLimitRule(id: "daily-hardcore", name: "Daily", thresholdMinutes: 10,
            breakLevel: .hardcore, protection: .init(timeZoneID: "UTC"))
        seed.selection.applicationTokens = [try fictionalRuleToken("daily-app")]
        let limit = h.install(seed)
        let trustedMidnight = ISO8601DateFormatter().date(from: "2026-10-29T00:00:00Z")!
        var env = h.environment
        env.markLimitThreshold = { FlintLimitThresholds.markReached($0, at: $1, in: h.defaults, clock: h.clock) }
        env.clearLimitThreshold = { FlintLimitThresholds.clear($0, in: h.defaults) }
        env.timeLimitIsShielded = { FlintLimitThresholds.hasReached($0, at: $1, in: h.defaults, clock: h.clock) }
        FlintLimitThresholds.markReached(limit, at: h.now, in: h.defaults, clock: h.clock)
        XCTAssertTrue(FlintLimitThresholds.hasReached(limit, at: h.now, in: h.defaults, clock: h.clock))

        let controller = FlintLimitsController(environment: env)
        h.center.held.removeAll()
        h.center.refused = [limit.activityName]
        h.cleared.removeAll()
        controller.reload()
        XCTAssertTrue(h.cleared.isEmpty)
        XCTAssertTrue(FlintLimitThresholds.hasReached(limit, at: h.now, in: h.defaults, clock: h.clock))
        XCTAssertEqual(receipts(h.defaults)[limit.activityName], .init(endsAt: trustedMidnight, cleared: false))

        // Same-boot +13h wall jump past midnight (no monotonic advance) must keep both shield and threshold.
        h.now.addTimeInterval(13 * 3600)
        controller.reload()
        XCTAssertTrue(h.cleared.isEmpty, "same-boot +13h wall jump must not clear exhausted Daily Time Limit shield")
        XCTAssertTrue(FlintLimitThresholds.hasReached(limit, at: h.now, in: h.defaults, clock: h.clock),
            "same-boot +13h wall jump must not clear exhausted Daily Time Limit threshold")
        XCTAssertEqual(receipts(h.defaults)[limit.activityName], .init(endsAt: trustedMidnight, cleared: false))

        // Genuine 12h monotonic advance reaches trusted midnight and clears both shield and threshold.
        h.advance(12 * 3600)
        controller.reload()
        XCTAssertTrue(h.cleared.contains(limit.storeName))
        XCTAssertFalse(FlintLimitThresholds.hasReached(limit, at: h.now, in: h.defaults, clock: h.clock))
        XCTAssertEqual(receipts(h.defaults)[limit.activityName], .init(endsAt: trustedMidnight, cleared: true))
    }

    private func activity(_ name: String) -> FlintActivityRegistration {
        .init(name: name, schedule: .init(intervalStart: .init(hour: 9), intervalEnd: .init(hour: 17), repeats: true),
              retainedUntil: end)
    }

    private func reconcile(_ request: FlintActivityRegistration, _ center: FakeActivityCenter,
                           _ defaults: UserDefaults, at now: Date, onRemove: (String) -> Void)
        -> FlintArmingHealth.DomainReport {
        FlintActivityRegistration.reconcile([request], prefix: "flint.rule.", enabled: 1,
            validationFailures: [], center: center, defaults: defaults, now: now, onRemove: onRemove)
    }

    private func receipts(_ defaults: UserDefaults) -> [String: FlintRetainedProtection.Receipt] {
        guard case .available(let receipts) = FlintRetainedProtection.load(from: defaults) else {
            XCTFail("expected readable receipts")
            return [:]
        }
        return receipts
    }

    private func withDefaults(_ body: (UserDefaults) throws -> Void) throws {
        let suite = "flint.tests.retained.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        try body(defaults)
    }
}
