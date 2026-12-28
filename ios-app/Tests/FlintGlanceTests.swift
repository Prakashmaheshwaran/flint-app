import XCTest
import Combine
import SwiftUI
import WidgetKit
import FlintCore
@testable import Flint

final class FlintGlanceTests: XCTestCase {
    func testHistoryWriterDeliversOnlyMainQueueSignalsToTheWidgetObserver() {
        let center = NotificationCenter()
        let received = expectation(description: "main queue history update")
        received.assertForOverFulfill = true
        let subscription = FlintGlanceObservation.historyChanges(in: center).sink {
            XCTAssertTrue(Thread.isMainThread)
            received.fulfill()
        }
        defer { subscription.cancel() }
        DispatchQueue.global(qos: .utility).async {
            center.post(name: Notification.Name("unrelated-change"), object: nil)
            center.post(name: FlintHistoryStore.didChangeNotification, object: nil)
        }
        wait(for: [received], timeout: 3)
    }

    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func input(_ state: FlintGlanceInput.Protection = .enforcing,
                       checked: TimeInterval = -10, valid: TimeInterval = 60,
                       end: TimeInterval = 600, session: Bool = true,
                       sessionArmed: Bool = true,
                       cause: FlintGlanceInput.Session.Cause = .manual,
                       history: FlintGlanceInput.History.Availability = .value,
                       seconds: TimeInterval? = 125, inProgress: Bool = false) -> FlintGlanceInput {
        .init(protection: state, checkedAt: now.addingTimeInterval(checked),
              validUntil: now.addingTimeInterval(valid),
              session: session ? .init(id: "fixture", cause: cause, tier: "Harder", isArmed: sessionArmed,
                                      startedAt: now.addingTimeInterval(-300),
                                      endsAt: now.addingTimeInterval(end)) : nil,
              protectionEndsAt: now.addingTimeInterval(end),
              next: .init(startsAt: now.addingTimeInterval(1200), endsAt: now.addingTimeInterval(1800)),
              history: .init(availability: history, seconds: seconds, inProgress: inProgress, readAt: now))
    }

    private func plan(_ value: FlintGlanceInput, optedIn: Bool = true,
                      system: Bool = true, at date: Date? = nil) -> FlintGlanceActivityPlan? {
        .make(value, optedIn: optedIn, systemEnabled: system, at: date ?? now)
    }

    func testEveryAuthorityStateMapsConservatively() {
        let expected: [FlintGlancePresentation.Status] = [
            .idle, .saved, .armed, .enforcing, .suspended, .pass, .degraded, .unavailable,
        ]
        for (state, status) in zip(FlintGlanceInput.Protection.allCases, expected) {
            let model = FlintGlancePresentation(input(state), at: now)
            XCTAssertEqual(model.status, status, "\(state)")
            XCTAssertEqual(model.countdownEnd != nil, state == .armed || state == .enforcing)
        }
    }

    func testNoSnapshotIsUnavailableNeverIdle() {
        let model = FlintGlancePresentation(.unavailable(at: now), at: now)
        XCTAssertEqual(model.status, .unavailable)
        XCTAssertNil(model.countdownEnd)
        XCTAssertEqual(model.historyValue, "Unavailable")
    }

    func testStaleSnapshotWithdrawsTimerNextAndEligibility() {
        let value = input(valid: 0)
        let model = FlintGlancePresentation(value, at: now)
        XCTAssertEqual(model.status, .stale)
        XCTAssertNil(model.countdownEnd)
        XCTAssertNil(model.nextStart)
        XCTAssertNil(plan(value))
    }

    func testFutureCheckAndInvertedValidityAreNotEvidence() {
        XCTAssertEqual(FlintGlancePresentation(input(checked: 1), at: now).status, .stale)
        XCTAssertEqual(FlintGlancePresentation(input(checked: -1, valid: -2), at: now).status, .stale)
        XCTAssertNil(plan(input(checked: 1)))
    }

    func testLogicalEndNeverBecomesCompletedOrContinuingTimer() {
        for end: TimeInterval in [-1, 0] {
            let model = FlintGlancePresentation(input(end: end), at: now)
            XCTAssertEqual(model.status, .expired)
            XCTAssertEqual(model.title, "Planned end reached")
            XCTAssertNil(model.countdownEnd)
            XCTAssertFalse(model.title.lowercased().contains("completed"))
            XCTAssertNil(plan(input(end: end)))
        }
    }

    func testCountdownAndActivityStopAtEarliestTrustedBoundary() {
        let value = input(valid: 60, end: 600)
        XCTAssertEqual(FlintGlancePresentation(value, at: now).countdownEnd, now.addingTimeInterval(60))
        XCTAssertEqual(plan(value)?.endsAt, now.addingTimeInterval(600))
        XCTAssertEqual(plan(value)?.staleAt, now.addingTimeInterval(60))
        XCTAssertEqual(FlintGlancePresentation(input(valid: 600, end: 30), at: now).countdownEnd,
                       now.addingTimeInterval(30))
        XCTAssertEqual(FlintGlanceActivityPlan.countdownLabel(endsAt: now.addingTimeInterval(600),
                                                            staleAt: now.addingTimeInterval(60)), "Check in")
        XCTAssertEqual(FlintGlanceActivityPlan.countdownLabel(endsAt: now.addingTimeInterval(30),
                                                            staleAt: now.addingTimeInterval(30)), "Planned time left")
    }

    func testActiveSessionAloneCannotAuthorizeActivity() {
        for state in FlintGlanceInput.Protection.allCases where ![.armed, .enforcing].contains(state) {
            XCTAssertNil(plan(input(state)), "\(state)")
        }
        XCTAssertNil(plan(input(session: false)))
        XCTAssertNil(plan(input(sessionArmed: false)))
    }

    func testActivityRequiresOptInAndOSAuthorization() {
        XCTAssertNil(plan(input(), optedIn: false))
        XCTAssertNil(plan(input(), system: false))
        XCTAssertNotNil(plan(input(.armed)))
    }

    func testDismissedSessionIsNotAutomaticallyRequestedAgain() {
        let value = plan(input())!
        XCTAssertTrue(value.mayRequest(lastRequestedSession: nil))
        XCTAssertFalse(value.mayRequest(lastRequestedSession: value.sessionID))
        XCTAssertTrue(value.mayRequest(lastRequestedSession: "previous-session"))
    }

    func testOnlyManualTimerPomodoroAreEligible() {
        for cause in FlintGlanceInput.Session.Cause.allCases {
            XCTAssertEqual(plan(input(cause: cause)) != nil, cause != .other)
        }
    }

    func testHostDeadFutureEntriesOnlyWithdrawClaims() {
        let value = input()
        let dates = FlintGlancePresentation.boundaries(value, after: now)
        XCTAssertTrue(dates.contains(now.addingTimeInterval(60)))
        XCTAssertTrue(dates.contains(now.addingTimeInterval(600)))
        XCTAssertTrue(dates.contains(now.addingTimeInterval(1200)))
        XCTAssertEqual(dates, dates.sorted())
        for date in dates {
            let model = FlintGlancePresentation(value, at: date)
            XCTAssertNil(model.countdownEnd)
            XCTAssertFalse(model.title.lowercased().contains("completed"))
        }
    }

    func testEveryHistoryAvailabilityPreservesMissingVersusZero() {
        XCTAssertEqual(FlintGlancePresentation(input(history: .unavailable, seconds: 0), at: now).historyValue,
                       "Unavailable")
        XCTAssertEqual(FlintGlancePresentation(input(history: .empty, seconds: 0), at: now).historyValue,
                       "No sessions yet")
        XCTAssertEqual(FlintGlancePresentation(input(seconds: 0), at: now).historyValue, "0m")
        XCTAssertEqual(FlintGlancePresentation(input(seconds: nil), at: now).historyValue, "No data")
        let degraded = FlintGlancePresentation(input(history: .degraded), at: now)
        XCTAssertEqual(degraded.historyValue, "2m")
        XCTAssertEqual(degraded.historyNote, "Some history couldn't be read")
        XCTAssertEqual(FlintGlancePresentation(input(inProgress: true), at: now).historyNote,
                       "In progress · as of update")
    }

    func testYesterdayHistoryDoesNotBecomeTodayZero() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: now)!
        let model = FlintGlancePresentation(input(), at: tomorrow, calendar: calendar)
        XCTAssertEqual(model.historyValue, "Unavailable")
    }

    func testCachedRunningHistoryWithdrawsProgressAtUnsupportedBoundaries() {
        let value = input(inProgress: true)
        XCTAssertTrue(FlintGlancePresentation(value, at: now).historyValue.contains("in progress at update"))
        for offset: TimeInterval in [60, 600] {
            let model = FlintGlancePresentation(value, at: now.addingTimeInterval(offset))
            XCTAssertEqual(model.historyValue, "2m · as of update")
            XCTAssertFalse(model.historyValue.contains("in progress"))
            XCTAssertEqual(model.historyNote, "Open Flint to refresh")
        }
        let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: now)!
        XCTAssertEqual(FlintGlancePresentation(value, at: tomorrow).historyValue, "Unavailable")
    }

    func testDurationNeverInventsOrOverflows() {
        XCTAssertEqual(FlintGlancePresentation.duration(1), "<1m")
        XCTAssertEqual(FlintGlancePresentation.duration(3600), "1h")
        XCTAssertEqual(FlintGlancePresentation.duration(3660), "1h 1m")
        XCTAssertEqual(FlintGlancePresentation.duration(-1), "Unavailable")
        XCTAssertEqual(FlintGlancePresentation.duration(.infinity), "Unavailable")
    }

    func testOnlyDeepLinkHasNoActionPayload() {
        XCTAssertEqual(FlintGlancePresentation.openURL.absoluteString, "flint://open")
        XCTAssertNil(URLComponents(url: FlintGlancePresentation.openURL, resolvingAgainstBaseURL: false)?.query)
    }

    func testPublicNamesAreBoundedAndControlCharactersDoNotReachSurfaces() {
        XCTAssertEqual(FlintGlancePresentation.sanitizedName(" Deep\n focus\u{202E} "), "Deep focus")
        XCTAssertEqual(FlintGlancePresentation.sanitizedName("\n\u{202E}"), "Focus session")
        XCTAssertEqual(FlintGlancePresentation.sanitizedName(String(repeating: "a", count: 100)).count, 64)
        var value = input()
        var session = value.session!
        session.name = "Deep study"
        value = .init(protection: value.protection, checkedAt: value.checkedAt, validUntil: value.validUntil,
                      session: session, protectionEndsAt: value.protectionEndsAt, next: value.next,
                      history: value.history, headline: .init(name: "Deep study", kind: "session", tier: "Harder"))
        XCTAssertEqual(plan(value)?.cause, "Deep study")
        XCTAssertEqual(FlintGlancePresentation(value, at: now).causeSummary, "Deep study · Harder")
    }

    private func project(version: Int = 1, state: String = "protected", observed: TimeInterval = -10,
                         validity: TimeInterval? = 600, reasons: [String] = [],
                         ends: [Date?]? = nil, recovery: Date? = nil) -> FlintGlanceInput {
        let fixture = input()
        return FlintGlanceStatusAdapter.project(version: version, observedAt: now.addingTimeInterval(observed),
            validUntil: validity.map { now.addingTimeInterval($0) }, state: state,
            session: fixture.session, enforcingEnds: ends ?? [now.addingTimeInterval(600)],
            next: fixture.next, recoveryUntil: recovery, degradedReasons: reasons,
            history: fixture.history, at: now)
    }

    func testBPublicStateProjectionAndGlobalRecovery() {
        for (state, expected) in [("protected", FlintGlanceInput.Protection.enforcing),
                                  ("not_protected", .idle), ("degraded", .degraded),
                                  ("suspended", .suspended), ("unavailable", .unavailable)] {
            XCTAssertEqual(project(state: state).protection, expected)
        }
        let passRecoveryInput = project(state: "suspended", recovery: now.addingTimeInterval(600))
        XCTAssertEqual(passRecoveryInput.protection, .pass)
        let passPlan = plan(passRecoveryInput)
        XCTAssertEqual(passPlan?.mode, .emergencyRecovery)
        XCTAssertEqual(passPlan?.cause, "Emergency Pass")
        XCTAssertEqual(passPlan?.tier, "Recovery")
        XCTAssertTrue(passPlan?.sessionID.hasPrefix("recovery:") == true)
        XCTAssertEqual(project(reasons: ["registration_unobserved"]).protection, .degraded)
        XCTAssertNil(plan(project(reasons: ["registration_unobserved"])))
    }

    func testBUnknownMissingUntrustedAndClockUncertainFailUnavailable() {
        for value in [project(version: 0), project(version: 2), project(state: "future_state"),
                      project(observed: 1), project(validity: nil), project(validity: 0),
                      project(reasons: ["time_uncertain"]), project(ends: [])] {
            XCTAssertEqual(value.protection, .unavailable)
            XCTAssertNil(plan(value))
            // Independently readable F history does not become a fabricated zero.
            XCTAssertEqual(FlintGlancePresentation(value, at: now).historyValue, "2m")
        }
    }

    func testBDisplayFreshnessIsBoundedIndependentlyOfLogicalEnd() {
        let value = project()
        XCTAssertEqual(value.validUntil, now.addingTimeInterval(600))
        XCTAssertEqual(value.protectionEndsAt, now.addingTimeInterval(600))
        XCTAssertEqual(plan(value)?.staleAt, now.addingTimeInterval(600))
        XCTAssertEqual(plan(value)?.endsAt, now.addingTimeInterval(600))
    }

    func testIdleRequiresTheWriterFreshnessDeadlineEvenWithoutUpcomingOccurrence() {
        let value = project(state: "not_protected")
        XCTAssertEqual(value.protection, .idle)
        XCTAssertEqual(value.validUntil, now.addingTimeInterval(600))
        XCTAssertEqual(FlintGlancePresentation(value, at: now).status, .idle)
        XCTAssertNil(plan(value))
        XCTAssertEqual(project(state: "not_protected", validity: nil).protection, .unavailable)
        XCTAssertEqual(project(validity: nil).protection, .unavailable)
    }

    func testBOverlapUntilNeverDropsLaterOrOpenEndedContributor() {
        XCTAssertEqual(project(ends: [now.addingTimeInterval(60), now.addingTimeInterval(600)]).protectionEndsAt,
                       now.addingTimeInterval(600))
        let openEnded = project(ends: [nil, now.addingTimeInterval(600)])
        XCTAssertNil(openEnded.protectionEndsAt)
        XCTAssertNotNil(plan(openEnded), "An unrelated open-ended cause cannot erase a finite armed session")
    }

    func testQuietCommitRemainsSupportedForHoursUntilTheWriterDeadline() {
        let value = project(observed: -7200, validity: 600)
        XCTAssertEqual(value.protection, .enforcing)
        XCTAssertEqual(value.checkedAt, now.addingTimeInterval(-7200))
        XCTAssertNotNil(plan(value))
        XCTAssertEqual(FlintGlancePresentation(value, at: now).status, .enforcing)
        for offset: TimeInterval in [600, 601] {
            let date = now.addingTimeInterval(offset)
            XCTAssertNil(plan(value, at: date))
            XCTAssertNil(FlintGlancePresentation(value, at: date).countdownEnd)
        }
    }

    @MainActor
    func testRapidSignalsCoalesceBehindAnAwaitAndOptOutWins() async {
        let queue = FlintGlanceRefreshQueue()
        var release: CheckedContinuation<Void, Never>?
        var entered: CheckedContinuation<Void, Never>?
        var passes: [Bool] = []
        var requests = 0
        let first = Task {
            await queue.refresh(optedIn: true) { enabled in
                passes.append(enabled)
                if passes.count == 1 {
                    await withCheckedContinuation { continuation in
                        release = continuation
                        entered?.resume()
                    }
                }
                if enabled && !queue.hasPending { requests += 1 }
            }
        }
        await withCheckedContinuation { continuation in
            if release != nil { continuation.resume() } else { entered = continuation }
        }
        for _ in 0..<20 { await queue.refresh(optedIn: true) { _ in XCTFail("overlapping mutation") } }
        await queue.refresh(optedIn: false) { _ in XCTFail("overlapping opt-out") }
        release?.resume()
        await first.value
        XCTAssertEqual(passes, [true, false])
        XCTAssertEqual(requests, 0, "the old refresh cannot request after opt-out")
        XCTAssertFalse(queue.hasPending)
        await queue.refresh(optedIn: true) { enabled in if enabled { requests += 1 } }
        XCTAssertEqual(requests, 1, "fresh opt-in allows one serialized request")
    }

    func testNextStartWithdrawsTheCachedClaimWithoutPredictingArming() {
        let value = input(valid: 3600, end: 2400, session: false)
        let date = now.addingTimeInterval(1200)
        let model = FlintGlancePresentation(value, at: date)
        XCTAssertEqual(model.status, .stale)
        XCTAssertNil(model.nextStart)
        XCTAssertNil(model.countdownEnd)
        XCTAssertTrue(FlintGlancePresentation.boundaries(value, after: now).contains(date))
    }

    func testNamedHeadlineKeepsItsOwnDeadlineAcrossOverlap() {
        var value = project(ends: [now.addingTimeInterval(60), now.addingTimeInterval(600)])
        value.headline = .init(name: "Strict A", kind: "recurringSchedule", tier: "Hardcore",
                               endsAt: now.addingTimeInterval(60))
        let model = FlintGlancePresentation(value, at: now)
        XCTAssertEqual(model.causeSummary, "Strict A · Hardcore")
        XCTAssertEqual(model.plannedEnd, now.addingTimeInterval(60))
        XCTAssertEqual(model.countdownEnd, now.addingTimeInterval(60))
        XCTAssertEqual(value.protectionEndsAt, now.addingTimeInterval(600))
        let boundary = FlintGlancePresentation(value, at: now.addingTimeInterval(60))
        XCTAssertEqual(boundary.status, .stale)
        XCTAssertNil(boundary.causeSummary)
        XCTAssertNil(boundary.countdownEnd)
        XCTAssertNil(boundary.plannedEnd)
        XCTAssertTrue(FlintGlancePresentation.boundaries(value, after: now).contains(now.addingTimeInterval(60)))

        value = project(ends: [nil, now.addingTimeInterval(600)])
        value.headline = .init(name: "Open-ended A", kind: "session", tier: "Easy", endsAt: nil)
        XCTAssertNil(FlintGlancePresentation(value, at: now).plannedEnd)
        XCTAssertNil(FlintGlancePresentation(value, at: now).countdownEnd)
    }

    func testEmergencyPassPreservesRecoveryUntilAcrossSuspendedHeadlines() {
        let recoveryUntil = now.addingTimeInterval(3600)
        let validUntil = now.addingTimeInterval(7200)
        let baseHistory = FlintGlanceInput.History(availability: .value, seconds: 125, inProgress: false, readAt: now)

        func passInput(headline: FlintGlanceInput.Cause?, sessionEnd: TimeInterval? = 600) -> FlintGlanceInput {
            let session = sessionEnd.map {
                FlintGlanceInput.Session(id: "suspended-session", cause: .manual, tier: "Hardcore",
                                         isArmed: true, startedAt: now.addingTimeInterval(-300),
                                         endsAt: now.addingTimeInterval($0))
            }
            return FlintGlanceInput(protection: .pass,
                                    checkedAt: now.addingTimeInterval(-10),
                                    validUntil: validUntil,
                                    session: session,
                                    protectionEndsAt: recoveryUntil,
                                    next: nil,
                                    history: baseHistory,
                                    headline: headline)
        }

        // Earlier suspended rule end must not overwrite recoveryUntil.
        let earlier = FlintGlancePresentation(
            passInput(headline: .init(name: "Work Hours", kind: "recurringSchedule", tier: "Hardcore",
                                      endsAt: now.addingTimeInterval(600))),
            at: now)
        XCTAssertEqual(earlier.status, .pass)
        XCTAssertEqual(earlier.plannedEnd, recoveryUntil)
        XCTAssertNil(earlier.countdownEnd)
        XCTAssertNil(earlier.causeSummary)

        // Already-expired suspended rule or session must not prematurely mark .pass as .stale.
        for expiredOffset: TimeInterval in [-60, 0] {
            let expiredHeadline = FlintGlancePresentation(
                passInput(headline: .init(name: "Ended Rule", kind: "recurringSchedule", tier: "Hardcore",
                                          endsAt: now.addingTimeInterval(expiredOffset)),
                          sessionEnd: expiredOffset),
                at: now)
            XCTAssertEqual(expiredHeadline.status, .pass, "offset \(expiredOffset)")
            XCTAssertEqual(expiredHeadline.plannedEnd, recoveryUntil, "offset \(expiredOffset)")
        }

        // Later suspended rule end must not extend plannedEnd beyond recoveryUntil.
        let later = FlintGlancePresentation(
            passInput(headline: .init(name: "Overnight", kind: "recurringSchedule", tier: "Hardcore",
                                      endsAt: now.addingTimeInterval(7200))),
            at: now)
        XCTAssertEqual(later.status, .pass)
        XCTAssertEqual(later.plannedEnd, recoveryUntil)

        // Open-ended suspended headline (endsAt == nil) must not wipe out recoveryUntil.
        let openEnded = FlintGlancePresentation(
            passInput(headline: .init(name: "Quiet time", kind: "session", tier: "Easy", endsAt: nil)),
            at: now)
        XCTAssertEqual(openEnded.status, .pass)
        XCTAssertEqual(openEnded.plannedEnd, recoveryUntil)

        // Once recoveryUntil is reached, presentation transitions cleanly to .expired.
        let finished = FlintGlancePresentation(
            passInput(headline: .init(name: "Overnight", kind: "recurringSchedule", tier: "Hardcore",
                                      endsAt: now.addingTimeInterval(7200))),
            at: recoveryUntil)
        XCTAssertEqual(finished.status, .expired)
        XCTAssertNil(finished.plannedEnd)
    }

    func testPomodoroPlannedRestActivityPlanBoundsStaleAtAndUsesRestState() throws {
        let restEnd = now.addingTimeInterval(300)
        let chainEnd = now.addingTimeInterval(3600)
        let baseHistory = FlintGlanceInput.History(availability: .value, seconds: 600, inProgress: false, readAt: now)

        func pomodoroInput(protection: FlintGlanceInput.Protection = .idle,
                           valid: TimeInterval = 600,
                           phase: FlintGlanceInput.Session.Phase? = .rest,
                           phaseEndsAt: Date? = restEnd) -> FlintGlanceInput {
            let session = FlintGlanceInput.Session(
                id: "pomo-1", cause: .pomodoro, tier: "Harder", isArmed: true,
                startedAt: now.addingTimeInterval(-1500), endsAt: chainEnd,
                name: "Deep study", phase: phase, round: 1, rounds: 4, phaseEndsAt: phaseEndsAt)
            return FlintGlanceInput(protection: protection,
                                    checkedAt: now.addingTimeInterval(-10),
                                    validUntil: now.addingTimeInterval(valid),
                                    session: session,
                                    protectionEndsAt: protection == .idle ? nil : chainEnd,
                                    next: nil,
                                    history: baseHistory)
        }

        // Rest phase with validUntil after phaseEndsAt bounds staleAt to phaseEndsAt.
        let restPlan = try XCTUnwrap(plan(pomodoroInput(protection: .idle, valid: 600, phase: .rest, phaseEndsAt: restEnd)))
        XCTAssertEqual(restPlan.phase, .rest)
        XCTAssertEqual(restPlan.phaseEndsAt, restEnd)
        XCTAssertEqual(restPlan.endsAt, chainEnd)
        XCTAssertEqual(restPlan.staleAt, restEnd)
        XCTAssertLessThanOrEqual(restPlan.staleAt, restEnd)
        XCTAssertEqual(FlintGlanceActivityPlan.countdownLabel(endsAt: restPlan.endsAt, staleAt: restPlan.staleAt,
                                                              phase: restPlan.phase, phaseEndsAt: restPlan.phaseEndsAt),
                       "Planned rest left")

        // When validUntil expires before restEnd, staleAt stays bounded by validUntil and prompts check-in.
        let shortValid = now.addingTimeInterval(120)
        let shortPlan = try XCTUnwrap(plan(pomodoroInput(protection: .idle, valid: 120, phase: .rest, phaseEndsAt: restEnd)))
        XCTAssertEqual(shortPlan.phase, .rest)
        XCTAssertEqual(shortPlan.phaseEndsAt, restEnd)
        XCTAssertEqual(shortPlan.staleAt, shortValid)
        XCTAssertLessThanOrEqual(shortPlan.staleAt, restEnd)
        XCTAssertEqual(FlintGlanceActivityPlan.countdownLabel(endsAt: shortPlan.endsAt, staleAt: shortPlan.staleAt,
                                                              phase: shortPlan.phase, phaseEndsAt: shortPlan.phaseEndsAt),
                       "Check in")

        // Expired or missing rest boundary never produces a planned-rest activity plan.
        XCTAssertNil(plan(pomodoroInput(protection: .idle, phase: .rest, phaseEndsAt: now)))
        XCTAssertNil(plan(pomodoroInput(protection: .idle, phase: .rest, phaseEndsAt: now.addingTimeInterval(-1))))
        XCTAssertNil(plan(pomodoroInput(protection: .idle, phase: .rest, phaseEndsAt: nil)))

        // Rest phase cannot override pass, suspended, degraded, saved, or unavailable states.
        for blocked in [FlintGlanceInput.Protection.pass, .suspended, .degraded, .saved, .unavailable] {
            XCTAssertNil(plan(pomodoroInput(protection: blocked, phase: .rest, phaseEndsAt: restEnd)), "\(blocked)")
        }

        // Active Pomodoro focus keeps focus phase and standard active-focus countdown behavior.
        let focusEnd = now.addingTimeInterval(900)
        let focusPlan = try XCTUnwrap(plan(pomodoroInput(protection: .enforcing, valid: 3600, phase: .focus, phaseEndsAt: focusEnd)))
        XCTAssertEqual(focusPlan.phase, .focus)
        XCTAssertEqual(focusPlan.phaseEndsAt, focusEnd)
        XCTAssertEqual(focusPlan.staleAt, chainEnd)

        if #available(iOS 16.1, *) {
            let restState = FlintFocusActivityAttributes.ContentState(
                cause: restPlan.cause, tier: restPlan.tier, startedAt: restPlan.startedAt,
                endsAt: restPlan.endsAt, staleAt: restPlan.staleAt, needsCheck: false,
                phase: restPlan.phase, phaseEndsAt: restPlan.phaseEndsAt)
            XCTAssertTrue(restState.isPlannedRest)
            XCTAssertEqual(restState.symbolName, "pause.circle.fill")
            XCTAssertEqual(restState.countdownEnd, restEnd)
            XCTAssertEqual(restState.countdownLabel, "Planned rest left")
            XCTAssertFalse(restState.showsCheckInIndicator)
            XCTAssertEqual(restState.displayEndLabel, "Focus resumes")
            XCTAssertEqual(restState.displayEndDate, restEnd)

            let checkInRestState = FlintFocusActivityAttributes.ContentState(
                cause: shortPlan.cause, tier: shortPlan.tier, startedAt: shortPlan.startedAt,
                endsAt: shortPlan.endsAt, staleAt: shortPlan.staleAt, needsCheck: false,
                phase: shortPlan.phase, phaseEndsAt: shortPlan.phaseEndsAt)
            XCTAssertEqual(checkInRestState.countdownEnd, shortValid)
            XCTAssertEqual(checkInRestState.countdownLabel, "Check in")
            XCTAssertTrue(checkInRestState.showsCheckInIndicator)

            let focusState = FlintFocusActivityAttributes.ContentState(
                cause: focusPlan.cause, tier: focusPlan.tier, startedAt: focusPlan.startedAt,
                endsAt: focusPlan.endsAt, staleAt: focusPlan.staleAt, needsCheck: false,
                phase: focusPlan.phase, phaseEndsAt: focusPlan.phaseEndsAt)
            XCTAssertFalse(focusState.isPlannedRest)
            XCTAssertEqual(focusState.symbolName, "flame.fill")
            XCTAssertEqual(focusState.countdownEnd, chainEnd)
            XCTAssertEqual(focusState.countdownLabel, "Planned time left")
            XCTAssertFalse(focusState.showsCheckInIndicator)
            XCTAssertEqual(focusState.displayEndLabel, "Planned end")
            XCTAssertEqual(focusState.displayEndDate, chainEnd)

            // Backward-compatible Codable decode for states serialized without phase fields.
            let encoded = try JSONEncoder().encode(restState)
            let roundTripped = try JSONDecoder().decode(FlintFocusActivityAttributes.ContentState.self, from: encoded)
            XCTAssertEqual(roundTripped, restState)

            let legacyPayload: [String: Any] = [
                "cause": "Deep study",
                "tier": "Harder",
                "startedAt": now.addingTimeInterval(-300).timeIntervalSinceReferenceDate,
                "endsAt": chainEnd.timeIntervalSinceReferenceDate,
                "staleAt": chainEnd.timeIntervalSinceReferenceDate,
                "needsCheck": false,
            ]
            let legacyJSON = try JSONSerialization.data(withJSONObject: legacyPayload)
            let decodedLegacy = try JSONDecoder().decode(FlintFocusActivityAttributes.ContentState.self, from: legacyJSON)
            XCTAssertEqual(decodedLegacy.cause, "Deep study")
            XCTAssertEqual(decodedLegacy.tier, "Harder")
            XCTAssertEqual(decodedLegacy.startedAt.timeIntervalSinceReferenceDate,
                           now.addingTimeInterval(-300).timeIntervalSinceReferenceDate, accuracy: 0.001)
            XCTAssertEqual(decodedLegacy.endsAt.timeIntervalSinceReferenceDate,
                           chainEnd.timeIntervalSinceReferenceDate, accuracy: 0.001)
            XCTAssertEqual(decodedLegacy.staleAt.timeIntervalSinceReferenceDate,
                           chainEnd.timeIntervalSinceReferenceDate, accuracy: 0.001)
            XCTAssertFalse(decodedLegacy.needsCheck)
            XCTAssertNil(decodedLegacy.phase)
            XCTAssertNil(decodedLegacy.phaseEndsAt)
            XCTAssertFalse(decodedLegacy.isPlannedRest)
        }
    }

    @MainActor
    private func assertHostedViewLaysOut<V: View>(_ view: V, width: CGFloat, height: CGFloat, label: String) {
        let host = UIHostingController(rootView: view)
        host.view.frame = CGRect(x: 0, y: 0, width: width, height: height)
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()
        let fitted = host.sizeThatFits(in: CGSize(width: width, height: height))
        XCTAssertGreaterThan(fitted.width, 0, "\(label) should measure non-zero width")
        XCTAssertGreaterThan(fitted.height, 0, "\(label) should measure non-zero height")
    }

    @MainActor
    func testGlanceViewsHostAndMeasureForRestFocusStaleAndAccessoryFamilies() {
        let restEnd = now.addingTimeInterval(300)
        let chainEnd = now.addingTimeInterval(3600)
        if #available(iOS 16.1, *) {
            let restState = FlintFocusActivityAttributes.ContentState(
                cause: "Deep study", tier: "Harder", startedAt: now.addingTimeInterval(-300),
                endsAt: chainEnd, staleAt: restEnd, needsCheck: false,
                phase: .rest, phaseEndsAt: restEnd)
            let focusState = FlintFocusActivityAttributes.ContentState(
                cause: "Deep study", tier: "Harder", startedAt: now.addingTimeInterval(-300),
                endsAt: chainEnd, staleAt: chainEnd, needsCheck: false,
                phase: .focus, phaseEndsAt: restEnd)
            assertHostedViewLaysOut(FlintFocusActivityView(state: restState, needsCheck: false),
                                    width: 340, height: 180, label: "Live Activity rest")
            assertHostedViewLaysOut(FlintFocusActivityView(state: restState, needsCheck: true),
                                    width: 340, height: 180, label: "Live Activity stale check")
            assertHostedViewLaysOut(FlintFocusActivityView(state: focusState, needsCheck: false),
                                    width: 340, height: 180, label: "Live Activity focus")
            #if DEBUG
            let fixtures = FlintUIPreviewGlance.liveActivityFixtures(at: now, filter: .allBreakPass)
            XCTAssertEqual(fixtures.map(\.id), ["break-active", "break-checkin", "break-stale", "pass-recovery", "pass-stale"])
            XCTAssertTrue(fixtures.allSatisfy { $0.sessionID.hasPrefix("glance-preview-") })
            for fixture in fixtures {
                assertHostedViewLaysOut(
                    FlintFocusActivityView(state: fixture.state, needsCheck: fixture.needsCheck),
                    width: 375, height: 220, label: "Live Activity \(fixture.id)"
                )
            }
            #endif
            XCTAssertTrue(FlintLiveActivitySetting.bodyCopy.contains("5-minute breaks"))
            XCTAssertTrue(FlintLiveActivitySetting.bodyCopy.contains("Emergency Pass recovery"))
            XCTAssertTrue(FlintLiveActivitySetting.bodyCopy.contains("Open Flint to check"))
            XCTAssertTrue(FlintLiveActivitySetting.bodyCopy.contains("App names, sites, and rule names are never shown."))
        }
        let entry = FlintGlanceEntry(date: now, input: input())
        XCTAssertEqual(entry.presentation.status, .enforcing)
        XCTAssertEqual(entry.presentation.historyValue, "2m")
        assertHostedViewLaysOut(FlintGlanceWidgetView(entry: entry, familyOverride: .accessoryRectangular),
                                width: 170, height: 72, label: "Widget accessoryRectangular")
        assertHostedViewLaysOut(FlintGlanceWidgetView(entry: entry, familyOverride: .systemSmall),
                                width: 160, height: 160, label: "Widget systemSmall")
        assertHostedViewLaysOut(FlintGlanceWidgetView(entry: entry, familyOverride: .systemMedium),
                                width: 340, height: 160, label: "Widget systemMedium")
    }
}
