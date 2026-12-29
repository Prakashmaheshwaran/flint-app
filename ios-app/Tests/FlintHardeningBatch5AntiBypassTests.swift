#if canImport(AppIntents) && canImport(FamilyControls) && canImport(ManagedSettings) && canImport(DeviceActivity)
import XCTest
import AppIntents
import FamilyControls
import ManagedSettings
import DeviceActivity
@testable import Flint
@testable import FlintCore

/// Regression tests for Hardening Batch 5 (`B-P1-1..3`, `B-P2-1..3`, `B-P3-1..4`, `B5-UX-01..04`).
final class FlintHardeningBatch5AntiBypassTests: XCTestCase {

    // MARK: - B-P1-1 & B5-UX-01: Shortcuts PIN & Lock-Screen Bypass + Zero Disclosure

    func testBP1_1_StartIntentsRequireLocalDeviceAuthenticationAndDefaultStartOnly() async throws {
        XCTAssertEqual(StartSessionIntent.authenticationPolicy, .requiresLocalDeviceAuthentication)
        XCTAssertEqual(StartPomodoroIntent.authenticationPolicy, .requiresLocalDeviceAuthentication)

        let h = try Batch5SessionHarness()
        defer { h.tearDown() }
        let appA = try h.selection("social")
        let appB = try h.selection("games")

        let runningEasy = try h.controller.startBlockNow(
            selection: appA,
            duration: 4 * 3_600,
            breakLevel: .easy,
            name: "Private Therapy",
            source: .manual,
            origin: .appUI,
            confirmed: true
        )

        let pinRecord = FlintPINRecord(
            version: 2,
            algorithm: .pbkdf2SHA256,
            hash: String(repeating: "b", count: 64),
            salt: "0123456789abcdef0123456789abcdef",
            iterations: 100_000
        )

        // 1. PIN set + running Easy session: refused even if replacing: true is passed, zero prompt, zero mutation.
        let oneMinuteEasy = FlintSessionRequest(durationMinutes: 1, breakLevel: .easy, name: "Focus")
        XCTAssertThrowsError(try FlintShortcutsRunner.prepare(
            oneMinuteEasy,
            replacing: false,
            controller: h.controller,
            selectionResolver: { _ in appB },
            pinStorageState: { .set(pinRecord) }
        )) { error in
            XCTAssertEqual(error as? FlintShortcutsError, .appLockRequiredToStart)
            let msg = (error as? LocalizedError)?.errorDescription ?? ""
            XCTAssertEqual(msg, "Flint is locked with a PIN. Open Flint and unlock it to change your running session.")
            assertNoPrivacyLeakOrSymbols(msg, secretName: "Private Therapy")
        }
        XCTAssertThrowsError(try FlintShortcutsRunner.start(
            oneMinuteEasy,
            confirmed: true,
            replacing: true,
            controller: h.controller,
            selectionResolver: { _ in appB },
            pinStorageState: { .set(pinRecord) }
        )) { error in
            XCTAssertEqual(error as? FlintShortcutsError, .appLockRequiredToStart)
        }
        XCTAssertEqual(h.store.active?.id, runningEasy.id)

        // 2. PIN storage unavailable + running session: fails closed with stateUnavailable.
        XCTAssertThrowsError(try FlintShortcutsRunner.prepare(
            oneMinuteEasy,
            controller: h.controller,
            selectionResolver: { _ in appB },
            pinStorageState: { .unavailable }
        )) { error in
            XCTAssertEqual(error as? FlintShortcutsError, .stateUnavailable)
            let msg = (error as? LocalizedError)?.errorDescription ?? ""
            XCTAssertEqual(msg, "Flint couldn’t read its protection state, so nothing was changed. Open Flint to check.")
            assertNoPrivacyLeakOrSymbols(msg, secretName: "Private Therapy")
        }
        XCTAssertEqual(h.store.active?.id, runningEasy.id)

        // 3. StartPomodoroIntent.prepareValidated also fails closed when PIN is set while running.
        XCTAssertThrowsError(try StartPomodoroIntent.prepareValidated(
            focusMinutes: 25,
            restMinutes: 5,
            rounds: 2,
            longRestMinutes: nil,
            longRestEvery: nil,
            appGroupID: nil,
            requestID: nil,
            saved: .standard,
            controller: h.controller,
            selectionResolver: { _ in appB },
            pinStorageState: { .set(pinRecord) }
        )) { error in
            XCTAssertEqual(error as? FlintShortcutsError, .appLockRequiredToStart)
        }

        // 4. PIN not set + default start-only (replacing: false) over running Easy session:
        //    refuses with sessionAlreadyRunning and zero prompts/leaks.
        var promptCalls = 0
        let prepStartOnly = try FlintShortcutsRunner.prepare(
            oneMinuteEasy,
            controller: h.controller,
            selectionResolver: { _ in appB },
            pinStorageState: { .notSet }
        )
        XCTAssertFalse(prepStartOnly.replacing)
        do {
            _ = try await FlintShortcutsRunner.runConfirmingIfNeeded(
                minutes: 1,
                replaying: prepStartOnly.replaying,
                confirm: { _ in promptCalls += 1 },
                start: {
                    try FlintShortcutsRunner.start(
                        prepStartOnly,
                        confirmed: $0,
                        replacementConfirmed: $1,
                        controller: h.controller,
                        pinStorageState: { .notSet }
                    )
                }
            )
            XCTFail("Expected .sessionAlreadyRunning")
        } catch let error as FlintShortcutsError {
            XCTAssertEqual(error, .sessionAlreadyRunning)
            let msg = try XCTUnwrap(error.errorDescription)
            XCTAssertEqual(msg, "A focus session is already running. Open Flint to manage it before starting another one.")
            assertNoPrivacyLeakOrSymbols(msg, secretName: "Private Therapy")
        }
        XCTAssertEqual(promptCalls, 0)
        XCTAssertEqual(h.store.active?.id, runningEasy.id)

        // 5. Running Hardcore session + Shortcut start-only: zero end-time or tier leak.
        h.advance(4 * 3_600 + 5)
        h.controller.finishIfExpired()
        let runningHardcore = try h.controller.startBlockNow(
            selection: appA,
            duration: 90 * 60,
            breakLevel: .hardcore,
            name: "Exam Lock",
            source: .manual,
            origin: .appUI,
            confirmed: true
        )
        let hcEndClock = FlintShortcutsRunner.clockText(try XCTUnwrap(runningHardcore.endsAt))
        let prepOverHardcore = try FlintShortcutsRunner.prepare(
            FlintSessionRequest(durationMinutes: 15, breakLevel: .hardcore, name: "Focus"),
            controller: h.controller,
            selectionResolver: { _ in appB },
            pinStorageState: { .notSet }
        )
        XCTAssertThrowsError(try FlintShortcutsRunner.start(
            prepOverHardcore,
            confirmed: false,
            controller: h.controller,
            pinStorageState: { .notSet }
        )) { error in
            XCTAssertEqual(error as? FlintShortcutsError, .sessionAlreadyRunning)
            let msg = (error as? LocalizedError)?.errorDescription ?? ""
            XCTAssertFalse(msg.contains(hcEndClock), "Must not leak Hardcore end time: \(msg)")
            assertNoPrivacyLeakOrSymbols(msg, secretName: "Exam Lock")
        }
        XCTAssertEqual(h.store.active?.id, runningHardcore.id)

        // 6. Idle + PIN set: starting a brand-new focus session succeeds cleanly.
        h.advance(90 * 60 + 5)
        h.controller.finishIfExpired()
        XCTAssertNil(h.store.active)
        let fresh = try FlintShortcutsRunner.start(
            FlintSessionRequest(durationMinutes: 25, breakLevel: .easy, name: "Focus"),
            confirmed: false,
            controller: h.controller,
            selectionResolver: { _ in appA },
            pinStorageState: { .set(pinRecord) }
        )
        XCTAssertEqual(h.store.active?.id, fresh.id)
    }

    // MARK: - B-P1-2: Emergency Pass handleRecoveryBoundary endSlack Wait

    func testBP1_2_HandleRecoveryBoundaryWaitsPreLockForEarlyCallbackAndResumesCleanly() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("flint-b5-pass-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        var wall = Date(timeIntervalSince1970: 1_800_000_000)
        var mono: TimeInterval = 50_000
        let boot = "boot-b5-pass"
        var marker: Date?
        let clock = FlintClock(
            now: { wall },
            monotonic: { mono },
            bootSessionID: { boot },
            calendar: {
                var c = Calendar(identifier: .gregorian)
                c.timeZone = TimeZone(secondsFromGMT: 0)!
                return c
            }
        )
        let ledger = FlintProtectionLedger(
            directory: dir,
            clock: clock,
            initializedMarker: { marker },
            setInitializedMarker: { marker = $0 },
            migrate: { state, now in state.importLegacyPass(.absent, at: now) }
        )

        var inTransitionLock = false
        var waitEvents: [(seconds: TimeInterval, heldLock: Bool)] = []
        var resumeCalls = 0
        var registerCalls = 0
        var stoppedCarriers: [String] = []
        var advanceClockOnWait = true

        let session = FlintActiveSession(
            id: "s-pass",
            name: "Focus",
            startedAt: wall,
            endsAt: wall.addingTimeInterval(7_200),
            breakLevel: .hardcore,
            monitorName: "flint.session.pass"
        )
        let scope = FlintPassScope(
            revision: "rev-1",
            sessions: [session],
            rules: [],
            stores: ["flint"]
        )

        let controller = FlintEmergencyPassController(environment: .init(
            ledger: { ledger },
            clock: clock,
            scope: { _, _ in scope },
            registerCarrier: { _, _, _ in registerCalls += 1 },
            stopCarrier: { stoppedCarriers.append($0) },
            terminate: { _, _ in },
            release: { _ in },
            resume: { _, _ in resumeCalls += 1 },
            emit: { _ in },
            transition: { body in
                inTransitionLock = true
                defer { inTransitionLock = false }
                body()
                return true
            },
            wait: { seconds in
                waitEvents.append((seconds, inTransitionLock))
                if advanceClockOnWait {
                    wall.addTimeInterval(seconds)
                    mono += seconds
                }
            }
        ))

        let preview = try controller.preview().get()
        let used = try controller.use(previewRevision: preview.revision, operationID: "op-b5-pass").get()
        let carrier = try XCTUnwrap(used.recovery?.carrierName)
        let registersAfterUse = registerCalls

        // 1. Callback 5 seconds early (> endSlack): must NOT wait or resume early.
        wall.addTimeInterval(3_595)
        mono += 3_595
        controller.handleRecoveryBoundary(activity: carrier)
        XCTAssertTrue(waitEvents.isEmpty)
        XCTAssertEqual(resumeCalls, 0)

        // 2. Orphan carrier name: must NOT wait; stops orphan carrier.
        controller.handleRecoveryBoundary(activity: FlintEmergencyPassController.carrierPrefix + "orphan")
        XCTAssertTrue(waitEvents.isEmpty)
        XCTAssertEqual(stoppedCarriers, [FlintEmergencyPassController.carrierPrefix + "orphan"])

        // 3. Callback 0.3s early (<= endSlack), with wait NOT advancing clock:
        //    under-lock drain re-verifies and NEVER resumes early.
        wall.addTimeInterval(4.7)
        mono += 4.7
        advanceClockOnWait = false
        controller.handleRecoveryBoundary(activity: carrier)
        XCTAssertEqual(waitEvents.count, 1)
        XCTAssertEqual(waitEvents[0].seconds, 0.3, accuracy: 0.01)
        XCTAssertFalse(waitEvents[0].heldLock, "endSlack wait must execute strictly before taking transition lock")
        XCTAssertEqual(resumeCalls, 0, "drain must never resume protection early if clock did not reach deadline")

        // 4. Callback 0.3s early (<= endSlack), normal wait advances clock -> resumes immediately with 0 extra re-arms.
        waitEvents.removeAll()
        let registersBeforeFinal = registerCalls
        advanceClockOnWait = true
        controller.handleRecoveryBoundary(activity: carrier)
        XCTAssertEqual(waitEvents.count, 1)
        XCTAssertEqual(waitEvents[0].seconds, 0.3, accuracy: 0.01)
        XCTAssertFalse(waitEvents[0].heldLock, "endSlack wait must execute strictly before taking transition lock")
        XCTAssertEqual(resumeCalls, 1, "early <= endSlack callback must resume protection immediately")
        XCTAssertEqual(registerCalls, registersBeforeFinal, "must not re-arm a padded carrier after waiting out endSlack")
        XCTAssertGreaterThanOrEqual(registersAfterUse, 1)
        let finalStatus = try controller.status().get()
        XCTAssertFalse(finalStatus.pass.isRecovering)
    }

    // MARK: - B-P1-3 & B5-UX-02: Immediate Hardcore Activation Confirmation (Editor & Travel Rebase)

    func testBP1_3_IdleHardcoreEditWeakenIntoActiveWindowRequiresConfirmationAndExposesExactCopy() throws {
        let h = try RuleHarness()
        defer { h.clean() }
        // Monday 2026-10-26 11:00 UTC = 07:00 America/New_York (idle for 09:00-17:00 NY)
        // and 11:00 Europe/London (ACTIVE inside 09:00-17:00 London).
        let formatter = ISO8601DateFormatter()
        h.now = try XCTUnwrap(formatter.date(from: "2026-10-26T11:00:00Z"))
        let london = try XCTUnwrap(TimeZone(identifier: "Europe/London"))
        let nyc = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let english = Locale(identifier: "en_US")

        let initial = FlintScheduleRule(
            id: "hc-work",
            name: "Deep Work",
            schedule: FlintSchedule(daysOfWeek: [2, 3, 4, 5, 6], startHour: 9, startMinute: 0, endHour: 17, endMinute: 0),
            breakLevel: .hardcore,
            allowListMode: true,
            enabled: true,
            protection: FlintRuleProtection(timeZoneID: nyc.identifier)
        )
        let installed = h.install(initial)
        XCTAssertNil(installed.occurrence(at: h.now, clock: h.clock))

        // 1. ScheduleEditor moving an idle Hardcore window over `now` (06:00-12:00 NY at 07:00 NY)
        //    is .editWeaken yet MUST require confirmation with immediateHardcoreActivation == true.
        var movedWindow = installed
        movedWindow.schedule = FlintSchedule(daysOfWeek: [2, 3, 4, 5, 6], startHour: 6, startMinute: 0, endHour: 12, endMinute: 0)
        let arbiter = FlintRuleArbiter(environment: h.environment)
        let editorResult = arbiter.upsert(movedWindow, confirmation: nil, origin: .interactive)
        guard case let .confirmationRequired(ticket, raisesTier) = editorResult else {
            return XCTFail("Expected .confirmationRequired for idle Hardcore moving over now, got \(editorResult)")
        }
        XCTAssertFalse(raisesTier)
        let preview = try XCTUnwrap(ticket.preview.first)
        XCTAssertTrue(preview.immediateHardcoreActivation)
        let materializedEnd = try XCTUnwrap(preview.window?.end)
        XCTAssertEqual(preview.timeZoneID, nyc.identifier)
        // Rule must remain unmutated before confirmation.
        XCTAssertEqual(h.load(FlintScheduleRule.self).first?.schedule, installed.schedule)

        // Verify exact Luma ScheduleEditor visual/spoken/announcement copy (B5-UX-02).
        XCTAssertEqual(RuleImmediateHardcorePresentation.headline, "Start this Hardcore schedule now?")
        XCTAssertEqual(RuleImmediateHardcorePresentation.confirmButtonTitle, "Save and start Hardcore")
        let expectedEndDisplay = FlintEndTimeFormatting.atDisplay(materializedEnd, relativeTo: h.now, timeZone: nyc, locale: english)
        let expectedEndSpoken = FlintEndTimeFormatting.atSpoken(materializedEnd, relativeTo: h.now, timeZone: nyc, locale: english)
        XCTAssertEqual(
            RuleImmediateHardcorePresentation.bodyText(end: materializedEnd, relativeTo: h.now, timeZone: nyc, locale: english),
            "Saving these hours will start blocking right away and stay locked \(expectedEndDisplay). You can’t end a Hardcore schedule early. An available Emergency Pass is a separate recovery option."
        )
        XCTAssertEqual(
            RuleImmediateHardcorePresentation.spokenBodyText(end: materializedEnd, relativeTo: h.now, timeZone: nyc, locale: english),
            "Saving these hours will start blocking right away and stay locked \(expectedEndSpoken). You can’t end a Hardcore schedule early. An available Emergency Pass is a separate recovery option."
        )
        XCTAssertEqual(
            RuleImmediateHardcorePresentation.confirmedAnnouncement(end: materializedEnd, relativeTo: h.now, timeZone: nyc, locale: english),
            "Saved. Hardcore schedule started and ends \(expectedEndSpoken)."
        )

        // 2. TravelTimeZoneSummary detects isHardcore + immediateTargetEnd for London target zone.
        let tzSummary = FlintTravelTimeZoneSummary.evaluate(
            schedules: h.load(FlintScheduleRule.self),
            limits: [],
            openLimits: [],
            at: h.now,
            clock: h.clock,
            currentTimeZone: london
        )
        let mismatch = try XCTUnwrap(tzSummary.mismatch)
        let ruleItem = try XCTUnwrap(mismatch.eligibleRules.first(where: { $0.id == "hc-work" }))
        XCTAssertTrue(ruleItem.isHardcore)
        let londonEnd = try XCTUnwrap(ruleItem.immediateTargetEnd)

        let badge = try XCTUnwrap(FlintTimeZonePresentation.immediateActivationBadgeText(
            for: ruleItem,
            currentTimeZoneID: london.identifier,
            now: h.now,
            locale: english
        ))
        let londonDisplayEnd = FlintEndTimeFormatting.atDisplay(londonEnd, relativeTo: h.now, timeZone: london, locale: english)
        let londonSpokenEnd = FlintEndTimeFormatting.atSpoken(londonEnd, relativeTo: h.now, timeZone: london, locale: english)
        XCTAssertEqual(badge, "Hardcore: starts blocking now, ends \(londonDisplayEnd)")
        XCTAssertFalse(badge.contains("—"))
        XCTAssertFalse(badge.contains("·"))
        XCTAssertFalse(badge.contains("→"))

        let rowVO = FlintTimeZonePresentation.eligibleRuleAccessibilityLabel(
            ruleItem,
            currentTimeZoneID: london.identifier,
            now: h.now,
            editDelayArmed: false,
            locale: english
        )
        let spokenNYC = FlintTimeZonePresentation.spokenTimeZoneName(nyc.identifier, locale: english)
        XCTAssertEqual(
            rowVO,
            "Deep Work, currently \(spokenNYC). Updating starts Hardcore blocking right away and ends \(londonSpokenEnd)."
        )
        XCTAssertFalse(rowVO.contains("·"))
        XCTAssertFalse(rowVO.contains("→"))

        // 3. rebaseIdleTimeZone without confirmation returns .confirmationRequired with a live ticket (never .unavailable, never silent commit).
        let schedulesController = FlintSchedulesController(environment: h.environment)
        let unconfirmed = schedulesController.rebaseIdleTimeZone(
            ruleIDs: ["hc-work"],
            to: london,
            origin: .interactive,
            confirmation: nil
        )
        guard case let .confirmationRequired(ruleIDs, immediateRules, confirmationTicket, skipped, targetID) = unconfirmed else {
            return XCTFail("Expected .confirmationRequired from rebaseIdleTimeZone, got \(unconfirmed)")
        }
        XCTAssertEqual(ruleIDs, ["hc-work"])
        XCTAssertTrue(skipped.isEmpty)
        XCTAssertEqual(targetID, london.identifier)
        XCTAssertEqual(immediateRules.count, 1)
        XCTAssertEqual(immediateRules[0].ruleID, "hc-work")
        XCTAssertEqual(h.load(FlintScheduleRule.self).first?.protection?.timeZoneID, nyc.identifier)

        // Verify exact Luma single & multi dialog copy.
        XCTAssertEqual(FlintTimeZonePresentation.immediateHardcoreDialogTitle(count: 1), "Start Hardcore blocking now?")
        XCTAssertEqual(FlintTimeZonePresentation.immediateHardcoreDialogTitle(count: 2), "Start 2 Hardcore schedules now?")
        XCTAssertEqual(FlintTimeZonePresentation.immediateHardcoreConfirmButtonTitle, "Update and start Hardcore")
        XCTAssertEqual(
            FlintTimeZonePresentation.immediateHardcoreDialogMessage(
                rules: immediateRules,
                targetTimeZoneID: london.identifier,
                now: h.now,
                locale: english
            ),
            "Updating “Deep Work” to London time starts blocking right away and stays locked \(londonSpokenEnd). You can’t end a Hardcore schedule early. An available Emergency Pass is a separate recovery option."
        )

        // Overnight & DST copy check (B5-UX-02): fall-back transition in America/New_York (2026-11-01).
        let dstRef = try XCTUnwrap(formatter.date(from: "2026-11-01T04:30:00Z")) // 12:30 AM EDT
        let dstEnd = try XCTUnwrap(formatter.date(from: "2026-11-01T06:30:00Z")) // 1:30 AM EST
        let dstMsg = RuleImmediateHardcorePresentation.spokenBodyText(end: dstEnd, relativeTo: dstRef, timeZone: nyc, locale: english)
        XCTAssertTrue(dstMsg.contains("EST"), "DST transition must include EST abbreviation: \(dstMsg)")
        XCTAssertFalse(dstMsg.contains("·"))
        XCTAssertFalse(dstMsg.contains("→"))

        let overnightRef = try XCTUnwrap(formatter.date(from: "2026-10-26T23:30:00Z")) // Mon 11:30 PM UTC
        let overnightEnd = try XCTUnwrap(formatter.date(from: "2026-10-27T01:00:00Z")) // Tue 1:00 AM UTC
        let utc = TimeZone(secondsFromGMT: 0)!
        let overnightSpoken = RuleImmediateHardcorePresentation.spokenBodyText(end: overnightEnd, relativeTo: overnightRef, timeZone: utc, locale: english)
        XCTAssertTrue(overnightSpoken.contains("Tuesday"), "Overnight spoken copy must include full weekday: \(overnightSpoken)")

        // 4. Explicit confirmation with the live ticket commits cleanly and activates in London time.
        let confirmed = schedulesController.rebaseIdleTimeZone(
            ruleIDs: ["hc-work"],
            to: london,
            origin: .interactive,
            confirmation: confirmationTicket
        )
        XCTAssertEqual(confirmed, .updated(updatedIDs: ["hc-work"], skipped: [], targetTimeZoneID: london.identifier))
        let rebased = try XCTUnwrap(h.load(FlintScheduleRule.self).first)
        XCTAssertEqual(rebased.protection?.timeZoneID, london.identifier)
        XCTAssertNotNil(rebased.occurrence(at: h.now, clock: h.clock))
    }

    func testB5_R1_TravelRebaseRejectsStaleTicketWhenSecondHardcoreEntersWindow() throws {
        let h = try RuleHarness()
        defer { h.clean() }
        // Monday 2026-10-26 13:59:55Z (06:59:55 PDT in America/Los_Angeles, 13:59:55 GMT in Europe/London)
        let formatter = ISO8601DateFormatter()
        h.now = try XCTUnwrap(formatter.date(from: "2026-10-26T13:59:55Z"))
        let losAngeles = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
        let london = try XCTUnwrap(TimeZone(identifier: "Europe/London"))

        let hcA = FlintScheduleRule(
            id: "hc-a",
            name: "Morning Hardcore",
            schedule: FlintSchedule(daysOfWeek: [2, 3, 4, 5, 6], startHour: 9, startMinute: 0, endHour: 17, endMinute: 0),
            breakLevel: .hardcore,
            allowListMode: true,
            enabled: true,
            protection: FlintRuleProtection(timeZoneID: losAngeles.identifier)
        )
        let hcB = FlintScheduleRule(
            id: "hc-b",
            name: "Afternoon Hardcore",
            schedule: FlintSchedule(daysOfWeek: [2, 3, 4, 5, 6], startHour: 14, startMinute: 0, endHour: 22, endMinute: 0),
            breakLevel: .hardcore,
            allowListMode: true,
            enabled: true,
            protection: FlintRuleProtection(timeZoneID: losAngeles.identifier)
        )
        _ = installSchedules([hcA, hcB], in: h)

        let controller = FlintSchedulesController(environment: h.environment)

        // Step 1 at 13:59:55Z: hc-a is immediately active in London (ends 17:00Z); hc-b is idle (starts 14:00Z).
        let previewOutcome = controller.rebaseIdleTimeZone(
            ruleIDs: ["hc-a", "hc-b"],
            to: london,
            origin: .interactive,
            confirmation: nil
        )
        guard case let .confirmationRequired(previewIDs, previewImmediate, staleTicket, previewSkipped, previewTarget) = previewOutcome else {
            return XCTFail("Expected .confirmationRequired at 13:59:55Z, got \(previewOutcome)")
        }
        XCTAssertEqual(previewIDs, ["hc-a", "hc-b"])
        XCTAssertTrue(previewSkipped.isEmpty)
        XCTAssertEqual(previewTarget, london.identifier)
        XCTAssertEqual(previewImmediate.map(\.ruleID), ["hc-a"])

        // Step 2: clock advances 10 seconds to 14:00:05Z while the user reads the dialog (hc-b is now active in London too).
        h.now = try XCTUnwrap(formatter.date(from: "2026-10-26T14:00:05Z"))
        h.monotonic += 10

        // Confirming with the stale 13:59:55Z ticket must NOT silently lock hc-b; it must return a fresh .confirmationRequired naming BOTH hc-a and hc-b.
        let staleConfirm = controller.rebaseIdleTimeZone(
            ruleIDs: ["hc-a", "hc-b"],
            to: london,
            origin: .interactive,
            confirmation: staleTicket
        )
        guard case let .confirmationRequired(freshIDs, freshImmediate, freshTicket, freshSkipped, freshTarget) = staleConfirm else {
            return XCTFail("Expected fresh .confirmationRequired after hc-b entered active window, got \(staleConfirm)")
        }
        XCTAssertEqual(freshIDs, ["hc-a", "hc-b"])
        XCTAssertTrue(freshSkipped.isEmpty)
        XCTAssertEqual(freshTarget, london.identifier)
        XCTAssertEqual(Set(freshImmediate.map(\.ruleID)), Set(["hc-a", "hc-b"]))
        XCTAssertNotEqual(freshTicket.fingerprint, staleTicket.fingerprint)

        // Verify neither rule was silently rebased or locked.
        let stillSaved = Dictionary(uniqueKeysWithValues: h.load(FlintScheduleRule.self).map { ($0.id, $0) })
        XCTAssertEqual(stillSaved["hc-a"]?.protection?.timeZoneID, losAngeles.identifier)
        XCTAssertEqual(stillSaved["hc-b"]?.protection?.timeZoneID, losAngeles.identifier)
        XCTAssertNil(stillSaved["hc-b"]?.occurrence(at: h.now, clock: h.clock))

        // Step 3: explicitly confirming the fresh live ticket succeeds and commits both rules.
        let liveConfirm = controller.rebaseIdleTimeZone(
            ruleIDs: ["hc-a", "hc-b"],
            to: london,
            origin: .interactive,
            confirmation: freshTicket
        )
        XCTAssertEqual(liveConfirm, .updated(updatedIDs: ["hc-a", "hc-b"], skipped: [], targetTimeZoneID: london.identifier))
        let rebased = Dictionary(uniqueKeysWithValues: h.load(FlintScheduleRule.self).map { ($0.id, $0) })
        XCTAssertEqual(rebased["hc-a"]?.protection?.timeZoneID, london.identifier)
        XCTAssertEqual(rebased["hc-b"]?.protection?.timeZoneID, london.identifier)
        XCTAssertNotNil(rebased["hc-a"]?.occurrence(at: h.now, clock: h.clock))
        XCTAssertNotNil(rebased["hc-b"]?.occurrence(at: h.now, clock: h.clock))
    }

    func testB5_R2_TravelRebaseMixedBatchExcludesIdleHardcoreFromImmediateList() throws {
        let h = try RuleHarness()
        defer { h.clean() }
        // Monday 2026-10-26 13:59:55Z: hc-a active 09:00-17:00 London, hc-b idle 14:00-22:00 London.
        let formatter = ISO8601DateFormatter()
        h.now = try XCTUnwrap(formatter.date(from: "2026-10-26T13:59:55Z"))
        let expectedEndA = try XCTUnwrap(formatter.date(from: "2026-10-26T17:00:00Z"))
        let futureEndB = try XCTUnwrap(formatter.date(from: "2026-10-26T22:00:00Z"))
        let losAngeles = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
        let london = try XCTUnwrap(TimeZone(identifier: "Europe/London"))
        let english = Locale(identifier: "en_US_POSIX")

        _ = installSchedules([
            FlintScheduleRule(
                id: "hc-a",
                name: "Morning Hardcore",
                schedule: FlintSchedule(daysOfWeek: [2, 3, 4, 5, 6], startHour: 9, startMinute: 0, endHour: 17, endMinute: 0),
                breakLevel: .hardcore,
                allowListMode: true,
                enabled: true,
                protection: FlintRuleProtection(timeZoneID: losAngeles.identifier)
            ),
            FlintScheduleRule(
                id: "hc-b",
                name: "Afternoon Hardcore",
                schedule: FlintSchedule(daysOfWeek: [2, 3, 4, 5, 6], startHour: 14, startMinute: 0, endHour: 22, endMinute: 0),
                breakLevel: .hardcore,
                allowListMode: true,
                enabled: true,
                protection: FlintRuleProtection(timeZoneID: losAngeles.identifier)
            ),
        ], in: h)

        let controller = FlintSchedulesController(environment: h.environment)
        let outcome = controller.rebaseIdleTimeZone(
            ruleIDs: ["hc-a", "hc-b"],
            to: london,
            origin: .interactive,
            confirmation: nil
        )
        guard case let .confirmationRequired(ruleIDs, immediateRules, _, skipped, targetID) = outcome else {
            return XCTFail("Expected .confirmationRequired for mixed batch, got \(outcome)")
        }
        XCTAssertEqual(ruleIDs, ["hc-a", "hc-b"])
        XCTAssertTrue(skipped.isEmpty)
        XCTAssertEqual(targetID, london.identifier)
        XCTAssertEqual(immediateRules.count, 1)
        XCTAssertEqual(immediateRules[0].ruleID, "hc-a")
        XCTAssertEqual(immediateRules[0].name, "Morning Hardcore")
        XCTAssertEqual(immediateRules[0].endsAt, expectedEndA)
        XCTAssertFalse(immediateRules.contains(where: { $0.ruleID == "hc-b" || $0.endsAt == futureEndB }))

        let message = FlintTimeZonePresentation.immediateHardcoreDialogMessage(
            rules: immediateRules,
            targetTimeZoneID: london.identifier,
            now: h.now,
            locale: english
        )
        let spokenEndA = FlintEndTimeFormatting.atSpoken(expectedEndA, relativeTo: h.now, timeZone: london, locale: english)
        let spokenEndB = FlintEndTimeFormatting.atSpoken(futureEndB, relativeTo: h.now, timeZone: london, locale: english)
        XCTAssertTrue(message.contains("Morning Hardcore"), "Dialog must name immediate rule hc-a: \(message)")
        XCTAssertTrue(message.contains(spokenEndA), "Dialog must name hc-a end time: \(message)")
        XCTAssertFalse(message.contains("Afternoon Hardcore"), "Dialog must not include idle hc-b: \(message)")
        XCTAssertFalse(message.contains(spokenEndB), "Dialog must not leak idle hc-b future end time: \(message)")
        XCTAssertFalse(message.contains("2 Hardcore"), "Dialog must not count idle hc-b as immediate: \(message)")
    }

    // MARK: - B-P2-1 & B5-UX-03: Pending One-Time Skip Edit/Disable Refusal & Stale Skip Cleanup

    func testBP2_1_PendingSkipBlocksWindowChangeAndDisableAndIgnoresStaleMismatchedSkips() throws {
        let h = try RuleHarness()
        defer { h.clean() }
        // Monday 2026-10-26 07:00 UTC (idle before 09:00-17:00 UTC)
        let formatter = ISO8601DateFormatter()
        h.now = try XCTUnwrap(formatter.date(from: "2026-10-26T07:00:00Z"))
        let utc = TimeZone(secondsFromGMT: 0)!
        let london = try XCTUnwrap(TimeZone(identifier: "America/New_York"))

        let base = FlintScheduleRule(
            id: "work-skip",
            name: "Work Hours",
            schedule: FlintSchedule(daysOfWeek: [2, 3, 4, 5, 6], startHour: 9, startMinute: 0, endHour: 17, endMinute: 0),
            breakLevel: .easy,
            allowListMode: true,
            enabled: true,
            protection: FlintRuleProtection(timeZoneID: utc.identifier)
        )
        let installed = h.install(base)
        let arbiter = FlintRuleArbiter(environment: h.environment)

        // Skip today's 09:00-17:00 occurrence.
        XCTAssertEqual(
            arbiter.skipNextOccurrence(id: installed.id, revision: installed.revision, confirmation: nil, origin: .interactive),
            .applied
        )
        let withSkip = try XCTUnwrap(h.load(FlintScheduleRule.self).first)
        let skippedWindow = try XCTUnwrap(withSkip.skippedOccurrence)
        XCTAssertEqual(withSkip.validSkippedWindow, skippedWindow)

        // 1. Changing times while skip is pending -> exact Luma refusal, zero mutation.
        var editedTimes = withSkip
        editedTimes.schedule = FlintSchedule(daysOfWeek: [2, 3, 4, 5, 6], startHour: 9, startMinute: 0, endHour: 18, endMinute: 0)
        XCTAssertEqual(
            arbiter.upsert(editedTimes, confirmation: nil, origin: .interactive),
            .invalid("Cancel the skipped occurrence before changing this schedule’s times.")
        )

        // 2. Changing timeZoneID while skip is pending -> exact Luma refusal.
        var editedZone = withSkip
        editedZone.protection?.timeZoneID = london.identifier
        XCTAssertEqual(
            arbiter.upsert(editedZone, confirmation: nil, origin: .interactive),
            .invalid("Cancel the skipped occurrence before changing this schedule’s times.")
        )

        // 3. Disabling while skip is pending -> exact Luma refusal.
        XCTAssertEqual(
            arbiter.setEnabled(FlintScheduleRule.self, id: withSkip.id, enabled: false, revision: withSkip.revision, confirmation: nil, origin: .interactive),
            .invalid("Cancel the skipped occurrence before turning off this schedule.")
        )
        let stillIntact = try XCTUnwrap(h.load(FlintScheduleRule.self).first)
        XCTAssertTrue(stillIntact.enabled)
        XCTAssertEqual(stillIntact.skippedOccurrence, skippedWindow)

        // 4. Stale mismatched skip left on disk (legacy record) is ignored by TravelTimeZone
        //    and cleared automatically by successor on next edit.
        var staleRule = withSkip
        staleRule.schedule = FlintSchedule(daysOfWeek: [2, 3, 4, 5, 6], startHour: 10, startMinute: 0, endHour: 16, endMinute: 0)
        // staleRule still holds 09:00-17:00 skippedOccurrence which no longer matches 10:00-16:00.
        XCTAssertNil(staleRule.validSkippedWindow)
        XCTAssertFalse(
            FlintTravelTimeZone.hasPendingSkippedOccurrence(staleRule, clock: h.clock),
            "Stale mismatched skip must not trigger phantom Travel Time-Zone lockout"
        )
        XCTAssertTrue(FlintDesiredRules.save([staleRule], key: .schedules, to: h.defaults))
        var renamed = staleRule
        renamed.name = "Work Hours Renamed"
        XCTAssertEqual(arbiter.upsert(renamed, confirmation: nil, origin: .interactive), .applied)
        let cleaned = try XCTUnwrap(h.load(FlintScheduleRule.self).first)
        XCTAssertNil(cleaned.skippedOccurrence, "successor must clear stale mismatched skippedOccurrence")
    }

    // MARK: - B-P2-2: Session Rearm Rollback & SessionAuthority.rearm Hygiene

    func testBP2_2_SessionAuthorityRearmGuardsAndControllerRearmRollsBackOnReadbackFailure() throws {
        let wall = Date(timeIntervalSince1970: 1_800_000_000)
        let selBytes = Data("selection-bytes".utf8)
        let original = FlintActiveSession(
            id: "s-rearm",
            name: "Focus",
            startedAt: wall,
            endsAt: wall.addingTimeInterval(3_600),
            breakLevel: .harder,
            monitorName: "flint.session.old"
        )
        let next = FlintActiveSession(
            id: "s-rearm",
            name: "Focus",
            startedAt: wall,
            endsAt: wall.addingTimeInterval(3_600),
            breakLevel: .harder,
            monitorName: "flint.session.new"
        )

        // 1. FlintSessionAuthority.rearm refuses non-.applied phase and revision overflow,
        //    clears stale restoresAppliedSession, and preserves selection ?? latest?.selection.
        var authority = FlintSessionAuthority(initializedAt: wall)
        authority.adopt(original)
        try authority.rearm(next, selection: selBytes)
        XCTAssertEqual(authority.latest?.phase, .installing)
        // Second rearm while still .installing MUST fail closed.
        XCTAssertThrowsError(try authority.rearm(next, selection: selBytes))

        // Restore previous retaining applied resources (phase == .applied, restoresAppliedSession == true, selection == selBytes),
        // then rearm(selection: nil): must clear restoresAppliedSession and preserve selBytes in both latest and previousApplication.
        try authority.restorePrevious(original, selection: selBytes, retainingAppliedResources: true, at: wall)
        XCTAssertEqual(authority.latest?.phase, .applied)
        XCTAssertEqual(authority.latest?.restoresAppliedSession, true)
        try authority.rearm(next, selection: nil)
        XCTAssertNil(authority.latest?.restoresAppliedSession, "rearm must clear stale restoresAppliedSession")
        XCTAssertEqual(authority.latest?.selection, selBytes, "rearm(selection: nil) must preserve latest?.selection")
        XCTAssertEqual(authority.latest?.previousApplication?.selection, selBytes, "rearm(selection: nil) must preserve previousApplication.selection")

        // After markApplied clears latest?.selection, rearm(selection: nil) still preserves previousApplication?.selection.
        try authority.markApplied(next)
        XCTAssertNil(authority.latest?.selection)
        try authority.rearm(original, selection: nil)
        XCTAssertEqual(authority.latest?.previousApplication?.selection, selBytes)

        // Revision near UInt64.max - 2 must throw.
        try authority.markApplied(original)
        authority.revision = UInt64.max - 2
        XCTAssertThrowsError(try authority.rearm(next, selection: selBytes))

        // 2. FlintSessionController.rearm rolls back authority and stops newly registered monitor on readback failure.
        let h = try Batch5SessionHarness()
        defer { h.tearDown() }
        let selection = try h.selection("rearm-rollback")
        let started = try h.controller.startBlockNow(
            selection: selection,
            duration: 30 * 60,
            breakLevel: .harder,
            name: "Focus",
            origin: .appUI,
            confirmed: true
        )
        let originalMonitor = started.monitorName
        h.advance(10)

        // Inject projection readback failure on the rearmed save (store keeps returning the old session).
        h.store.rejectNextSave = true
        h.controller.handleMonitorEvent(.intervalDidEnd, activity: originalMonitor)

        let stateAfterFailure = try h.ledger().peek().get()
        let latestAfter = try XCTUnwrap(stateAfterFailure.sessionAuthority?.latest)
        XCTAssertEqual(latestAfter.phase, .applied, "rearm readback failure must roll authority back to .applied")
        XCTAssertEqual(latestAfter.session.monitorName, originalMonitor, "rearm rollback must restore original session")
        XCTAssertEqual(h.store.active?.monitorName, originalMonitor)
        let leakedMonitors = h.registrar.registered.subtracting([originalMonitor])
        XCTAssertTrue(leakedMonitors.isEmpty, "rearm rollback must stop newly registered monitor, leaked: \(leakedMonitors)")
    }

    // MARK: - B-P2-3 & B5-UX-04: Matured Harder Replacement Wait Copy & Confirmation Flow

    func testBP2_3_MaturedHarderReplacementWaitNeverSaysOneMinuteAndConfirmsInAppUI() throws {
        // 1. Exact Luma B5-UX-04 error descriptions.
        XCTAssertEqual(
            FlintSessionError.replacementWaiting(remaining: 0).errorDescription,
            "Wait finished. Ask again in Flint to replace the running session."
        )
        XCTAssertFalse(
            (FlintSessionError.replacementWaiting(remaining: 0).errorDescription ?? "").contains("1 minute")
        )
        XCTAssertEqual(
            FlintSessionError.replacementWaiting(remaining: -5).errorDescription,
            "Wait finished. Ask again in Flint to replace the running session."
        )
        XCTAssertEqual(
            FlintSessionError.replacementWaiting(remaining: 60).errorDescription,
            "The running session is Harder. Wait 1 minute, then ask again to replace it."
        )

        // 2. Exact Luma StartFocusConfirmationCopy for matured Harder waits.
        XCTAssertEqual(
            StartFocusConfirmationCopy.title(for: .replaceAfterHarderWait(runningName: "Deep Work"), breakLevel: .easy),
            "Replace the running session?"
        )
        XCTAssertEqual(
            StartFocusConfirmationCopy.confirmButtonTitle(for: .replaceAfterHarderWait(runningName: "Deep Work"), breakLevel: .easy),
            "Replace"
        )
        XCTAssertEqual(
            StartFocusConfirmationCopy.message(
                for: .replaceAfterHarderWait(runningName: "Deep Work"),
                breakLevel: .easy,
                committedMinutes: 25,
                pomodoroPlan: nil
            ),
            "Your Harder wait is finished. Replace the running session with this 25-minute block?"
        )
        XCTAssertEqual(
            StartFocusConfirmationCopy.message(
                for: .replaceAfterHarderWait(runningName: "Deep Work"),
                breakLevel: .easy,
                committedMinutes: 0,
                pomodoroPlan: nil
            ),
            "Your Harder wait is finished. Replace the running session with this open-ended block?"
        )
        XCTAssertEqual(
            StartFocusConfirmationCopy.title(for: .hardcoreReplacingAfterHarderWait(runningName: "Deep Work"), breakLevel: .hardcore),
            "Replace with a Hardcore block?"
        )
        XCTAssertEqual(
            StartFocusConfirmationCopy.confirmButtonTitle(for: .hardcoreReplacingAfterHarderWait(runningName: "Deep Work"), breakLevel: .hardcore),
            "Replace with Hardcore"
        )
        XCTAssertEqual(
            StartFocusConfirmationCopy.message(
                for: .hardcoreReplacingAfterHarderWait(runningName: "Deep Work"),
                breakLevel: .hardcore,
                committedMinutes: 45,
                pomodoroPlan: nil
            ),
            "Your Harder wait is finished. Replace the running session with a 45-minute Hardcore block? You can’t end a Hardcore block early. It ends on its own, or with your Emergency Pass."
        )
        let pomodoroPlan = try XCTUnwrap(FlintPomodoroPlan(focusMinutes: 25, restMinutes: 5, rounds: 3))
        let pomodoroHardcoreAfterWait = StartFocusConfirmationCopy.message(
            for: .hardcoreReplacingAfterHarderWait(runningName: "Deep Work"),
            breakLevel: .hardcore,
            committedMinutes: pomodoroPlan.totalMinutes,
            pomodoroPlan: pomodoroPlan
        )
        XCTAssertTrue(pomodoroHardcoreAfterWait.contains("3 rounds of 25 minutes"))
        XCTAssertTrue(pomodoroHardcoreAfterWait.contains("5-minute rests"))
        XCTAssertTrue(pomodoroHardcoreAfterWait.contains("\(pomodoroPlan.totalMinutes) minutes total"))
        XCTAssertFalse(pomodoroHardcoreAfterWait.contains("—"))
        XCTAssertFalse(pomodoroHardcoreAfterWait.contains("·"))
        XCTAssertFalse(pomodoroHardcoreAfterWait.contains("→"))

        // 3. End-to-end controller flow: matured Harder wait for .appUI throws .needsConfirmation(.replaceAfterHarderWait),
        //    never .replacementWaiting(remaining: 0), and confirming with replacementConfirmed: true replaces cleanly.
        let h = try Batch5SessionHarness()
        defer { h.tearDown() }
        let appA = try h.selection("social")
        let appB = try h.selection("video")

        let runningHarder = try h.controller.startBlockNow(
            selection: appA,
            duration: 60 * 60,
            breakLevel: .harder,
            name: "Deep Work",
            origin: .appUI,
            confirmed: true
        )

        // Initiate weaker replacement -> starts 60s Harder wait.
        XCTAssertThrowsError(try h.controller.startBlockNow(
            selection: appB,
            duration: 25 * 60,
            breakLevel: .easy,
            name: "Focus",
            origin: .appUI,
            replacing: true,
            confirmed: false,
            replacementConfirmed: false
        )) { error in
            XCTAssertEqual(error as? FlintSessionError, .replacementWaiting(remaining: 60))
        }

        // Wait matures -> unconfirmed .appUI asks explicit replacement confirmation (not replacementWaiting(0)).
        h.advance(60)
        XCTAssertThrowsError(try h.controller.startBlockNow(
            selection: appB,
            duration: 25 * 60,
            breakLevel: .easy,
            name: "Focus",
            origin: .appUI,
            replacing: true,
            confirmed: false,
            replacementConfirmed: false
        )) { error in
            XCTAssertEqual(error as? FlintSessionError, .needsConfirmation(.replaceAfterHarderWait(runningName: "Deep Work")))
        }

        // Confirmed replacement commits cleanly.
        let replaced = try h.controller.startBlockNow(
            selection: appB,
            duration: 25 * 60,
            breakLevel: .easy,
            name: "Focus",
            origin: .appUI,
            replacing: true,
            confirmed: false,
            replacementConfirmed: true
        )
        XCTAssertNotEqual(replaced.id, runningHarder.id)
        XCTAssertEqual(h.store.active?.id, replaced.id)

        // Also verify matured Harder wait into Hardcore throws .hardcoreReplacingAfterHarderWait.
        let secondHarder = try h.controller.startBlockNow(
            selection: appA,
            duration: 60 * 60,
            breakLevel: .harder,
            name: "Study",
            origin: .appUI,
            replacing: true,
            confirmed: true,
            replacementConfirmed: true
        )
        XCTAssertThrowsError(try h.controller.startBlockNow(
            selection: appB,
            duration: 30 * 60,
            breakLevel: .hardcore,
            name: "Focus",
            origin: .appUI,
            replacing: true,
            confirmed: false,
            replacementConfirmed: false
        )) { error in
            XCTAssertEqual(error as? FlintSessionError, .replacementWaiting(remaining: 60))
        }
        h.advance(60)
        XCTAssertThrowsError(try h.controller.startBlockNow(
            selection: appB,
            duration: 30 * 60,
            breakLevel: .hardcore,
            name: "Focus",
            origin: .appUI,
            replacing: true,
            confirmed: false,
            replacementConfirmed: false
        )) { error in
            XCTAssertEqual(error as? FlintSessionError, .needsConfirmation(.hardcoreReplacingAfterHarderWait(runningName: "Study")))
        }
        let replacedHC = try h.controller.startBlockNow(
            selection: appB,
            duration: 30 * 60,
            breakLevel: .hardcore,
            name: "Focus",
            origin: .appUI,
            replacing: true,
            confirmed: true,
            replacementConfirmed: true
        )
        XCTAssertNotEqual(replacedHC.id, secondHarder.id)
        XCTAssertEqual(replacedHC.breakLevel, .hardcore)
    }

    // MARK: - B-P3-1: Shield Counter Far-Future Wall-Jump Protection

    func testBP3_1_ShieldCounterForwardWallJumpPreservesLocalCounts() throws {
        let suite = "flint.tests.b5.shieldCounter.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        let formatter = ISO8601DateFormatter()
        let dec27 = try XCTUnwrap(formatter.date(from: "2026-12-27T12:00:00Z"))
        let dec28 = try XCTUnwrap(formatter.date(from: "2026-12-28T12:00:00Z"))
        let jumpedPlus100d = try XCTUnwrap(utc.date(byAdding: .day, value: 100, to: dec28))

        let store = FlintShieldCounterStore(
            defaults: { defaults },
            debounce: FlintShieldCounterDebounce(minimumInterval: 0),
            calendar: { utc },
            now: { dec28 }
        )

        // Seed Dec 27 = 3, Dec 28 = 2 -> (today: 2, 7d: 5).
        XCTAssertTrue(store.recordBestEffort(now: dec27, uptime: 10))
        XCTAssertTrue(store.recordBestEffort(now: dec27, uptime: 20))
        XCTAssertTrue(store.recordBestEffort(now: dec27, uptime: 30))
        XCTAssertTrue(store.recordBestEffort(now: dec28, uptime: 40))
        XCTAssertTrue(store.recordBestEffort(now: dec28, uptime: 50))
        let before = store.summary(now: dec28, calendar: utc)
        XCTAssertEqual(before.todayCount, 2)
        XCTAssertEqual(before.last7DaysCount, 5)

        // Brief +100-day forward clock jump during shield presentation must NOT wipe local counts.
        XCTAssertTrue(store.recordBestEffort(now: jumpedPlus100d, uptime: 60))

        // Clock returns to Dec 28: counts must remain intact.
        let afterReturn = store.summary(now: dec28, calendar: utc)
        XCTAssertEqual(afterReturn.availability, .value)
        XCTAssertEqual(afterReturn.todayCount, 2)
        XCTAssertEqual(afterReturn.last7DaysCount, 5)

        // Next real write on Dec 28 cleans up the bogus +100d key while preserving real history.
        XCTAssertTrue(store.recordBestEffort(now: dec28, uptime: 70))
        let raw = try XCTUnwrap(defaults.data(forKey: FlintShieldCounterStore.storageKey))
        let snapshot = try JSONDecoder().decode(FlintShieldCounterSnapshot.self, from: raw)
        XCTAssertEqual(snapshot.countsByDay["2026-12-27"], 3)
        XCTAssertEqual(snapshot.countsByDay["2026-12-28"], 3)
        XCTAssertNil(snapshot.countsByDay[FlintShieldCounterStore.dayKey(for: jumpedPlus100d, calendar: utc)])
    }

    // MARK: - B-P3-2: FocusHistoryModel Autoupdating Calendar Default

    @MainActor
    func testBP3_2_FocusHistoryModelDefaultsToAutoupdatingCurrentCalendar() {
        let model = FocusHistoryModel(
            sink: FlintHistorySink(store: FlintHistoryStore(directory: nil)),
            activeSession: { nil }
        )
        XCTAssertEqual(model.configuredCalendar, Calendar.autoupdatingCurrent)
    }

    // MARK: - B-P3-3: Bounded ShieldAction Storage Check & clearPINRecord Lockout Verification

    func testBP3_3_ClearPINRecordVerifiesLockoutRemovalAndScheduleStorageReadyUsesBoundedWait() throws {
        let suite = "flint.tests.b5.pin.\(UUID().uuidString)"
        let store = try XCTUnwrap(FlintGroupStore(suiteName: suite))
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }

        let record = FlintPINRecord(
            version: 2,
            algorithm: .pbkdf2SHA256,
            hash: String(repeating: "c", count: 64),
            salt: "0123456789abcdef0123456789abcdef",
            iterations: 100_000
        )
        XCTAssertTrue(store.savePINRecord(record))
        let anchor = FlintLedgerInstant(
            wall: Date(timeIntervalSince1970: 1_800_000_000),
            monotonic: 120,
            bootID: "boot-1"
        )
        XCTAssertTrue(store.savePINLockoutState(FlintPINLockoutState(failedAttempts: 5, cooldownSeconds: 30, anchor: anchor)))
        XCTAssertTrue(store.clearPINRecord())
        XCTAssertEqual(store.pinStorageState(), .notSet)
        XCTAssertEqual(store.pinLockoutStorageState(), .absent)

        // Bounded scheduleStorageReady check succeeds cleanly on an initialized rule store.
        let h = try RuleHarness()
        defer { h.clean() }
        XCTAssertTrue(FlintRuleStoreLock.prepareInitialization(environment: h.environment))
        XCTAssertTrue(FlintGroupStore.scheduleStorageReady(in: h.defaults, timeout: 0.1))
    }

    // MARK: - B-P3-4: CSV Formula Neutralization for Leading `|` and Unicode Whitespace

    func testBP3_4_CSVExporterNeutralizesPipeAndUnicodeWhitespaceFormulaPrefixes() {
        XCTAssertEqual(FlintHistoryCSVExporter.escapeField("|cmd"), "'|cmd")
        XCTAssertEqual(FlintHistoryCSVExporter.escapeField("\u{00A0}=SUM(A1)"), "'\u{00A0}=SUM(A1)")
        XCTAssertEqual(FlintHistoryCSVExporter.escapeField("\u{2003}+1+1"), "'\u{2003}+1+1")
        XCTAssertEqual(FlintHistoryCSVExporter.escapeField("\u{3000}-2"), "'\u{3000}-2")
        XCTAssertEqual(FlintHistoryCSVExporter.escapeField("\u{00A0}@SUM(1,2)"), "\"'\u{00A0}@SUM(1,2)\"")
        XCTAssertEqual(FlintHistoryCSVExporter.escapeField("\u{2002}|calc"), "'\u{2002}|calc")
        XCTAssertEqual(FlintHistoryCSVExporter.escapeField("America/New_York"), "America/New_York")
        XCTAssertEqual(FlintHistoryCSVExporter.escapeField("normal text"), "normal text")
    }

    // MARK: - Helpers

    @discardableResult
    private func installSchedules(_ rules: [FlintScheduleRule], in h: RuleHarness) -> [FlintScheduleRule] {
        XCTAssertTrue(FlintRuleStoreLock.prepareInitialization(environment: h.environment))
        let prepared = rules.map { initial -> FlintScheduleRule in
            var rule = initial
            let occurrence = rule.templateOccurrence(at: h.now)
            rule.protection?.occurrence = occurrence
            FlintRuleOccurrenceClock.observe(&rule, clock: h.clock)
            if rule.enabled {
                h.center.held[.init(rule.activityName)] = rule.registration(clock: h.clock)
            }
            return rule
        }
        XCTAssertTrue(FlintDesiredRules.save(prepared, key: .schedules, to: h.defaults))
        return prepared
    }

    private func assertNoPrivacyLeakOrSymbols(
        _ message: String,
        secretName: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertFalse(message.contains(secretName), "Must not leak custom name '\(secretName)': \(message)", file: file, line: line)
        XCTAssertFalse(message.contains("Hardcore"), "Must not leak Hardcore tier: \(message)", file: file, line: line)
        XCTAssertFalse(message.contains("Harder"), "Must not leak Harder tier: \(message)", file: file, line: line)
        XCTAssertFalse(message.contains("Easy"), "Must not leak Easy tier: \(message)", file: file, line: line)
        XCTAssertFalse(message.contains("·"), "VoiceOver/Siri copy must not contain '·': \(message)", file: file, line: line)
        XCTAssertFalse(message.contains("→"), "VoiceOver/Siri copy must not contain '→': \(message)", file: file, line: line)
    }
}

// MARK: - Isolated Batch 5 Session Test Harness

private final class Batch5SessionHarness {
    let shield = Batch5FakeShield()
    let web = Batch5FakeWebRestrictions()
    let registrar = Batch5FakeRegistrar()
    let store = Batch5FakeStore()
    let suiteName: String
    let defaults: UserDefaults
    let ledgerDirectory: URL
    var now = Date(timeIntervalSince1970: 1_800_000_000)
    var monotonic: TimeInterval = 50_000
    var boot: String? = "boot-batch5"
    var ledgerMarker: Date?

    init() throws {
        suiteName = "flint.tests.batch5.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
        ledgerDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("flint-batch5-\(UUID().uuidString)", isDirectory: true)
    }

    func tearDown() {
        try? FileManager.default.removeItem(at: ledgerDirectory)
        defaults.removePersistentDomain(forName: suiteName)
    }

    func advance(_ seconds: TimeInterval) {
        now.addTimeInterval(seconds)
        monotonic += seconds
    }

    func selection(_ label: String) throws -> FamilyActivitySelection {
        var s = FamilyActivitySelection()
        s.applicationTokens = [try fictionalRuleToken(label) as ApplicationToken]
        shield.tag(s, as: label)
        return s
    }

    func ledger() -> FlintProtectionLedger {
        FlintProtectionLedger(
            directory: ledgerDirectory,
            clock: flintClock,
            initializedMarker: { [unowned self] in self.ledgerMarker },
            setInitializedMarker: { [unowned self] in self.ledgerMarker = $0 },
            migrate: { state, now in state.importLegacyPass(.absent, at: now) }
        )
    }

    var flintClock: FlintClock {
        FlintClock(
            now: { [unowned self] in self.now },
            monotonic: { [unowned self] in self.monotonic },
            bootSessionID: { [unowned self] in self.boot },
            calendar: {
                var cal = Calendar(identifier: .gregorian)
                cal.timeZone = TimeZone(secondsFromGMT: 0)!
                return cal
            }
        )
    }

    var controller: FlintSessionController {
        let store = self.store
        let defaults = self.defaults
        let directory = self.ledgerDirectory
        let clock = self.flintClock
        return FlintSessionController(environment: FlintSessionEnvironment(
            store: { store },
            shield: shield,
            webRestrictions: web,
            registrar: registrar,
            isAuthorized: { true },
            clock: clock,
            healthDefaults: { defaults },
            ledger: { [unowned self] in self.ledger() },
            publishStatus: {},
            transitionLock: { FlintSessionTransitionLock(directory: directory, timeout: 0.2) },
            monitorLockTimeout: 1,
            wait: { _ in },
            reconcileEmergencyPass: { true },
            prepareNewSession: { _ in .success(()) },
            recoveryGate: { .enforcing },
            captureRemovalGuard: { false },
            reconcileRemovalGuard: {}
        ))
    }
}

private final class Batch5FakeWebRestrictions: FlintSessionWebRestricting {
    func reconcile(_ session: FlintActiveSession, clock: FlintClock) {}
}

private final class Batch5FakeShield: FlintSessionShielding {
    private var labels: [Data: String] = [:]

    func tag(_ selection: FamilyActivitySelection, as label: String) {
        if let data = try? JSONEncoder().encode(selection) {
            labels[data] = label
        }
    }

    private func label(for selection: FamilyActivitySelection) -> String {
        if let data = try? JSONEncoder().encode(selection), let found = labels[data] {
            return found
        }
        return "default"
    }

    func counts(of selection: FamilyActivitySelection) -> FlintSelectionCounts {
        FlintSelectionCounts(
            applications: max(1, selection.applicationTokens.count),
            categories: selection.categoryTokens.count,
            webDomains: selection.webDomainTokens.count
        )
    }

    func targets(of selection: FamilyActivitySelection) -> FlintSessionTargets {
        FlintSessionTargets(applications: [label(for: selection)])
    }

    func fingerprint(of selection: FamilyActivitySelection) -> String {
        label(for: selection)
    }

    func applyBlockList(_ selection: FamilyActivitySelection) throws {}
    func clear() {}
    func retainsAppliedSettings() -> Bool { false }
}

private final class Batch5FakeRegistrar: FlintSessionActivityRegistering {
    var started: [String] = []
    var stopped: [String] = []
    var registered: Set<String> = []

    func startMonitoring(_ name: String, plan: FlintSessionAutoClearPlan) throws {
        started.append(name)
        registered.insert(name)
    }

    func stopMonitoring(_ names: [String]) {
        stopped += names
        registered.subtract(names)
    }

    func registeredActivityNames() -> Set<String> { registered }
}

private final class Batch5FakeStore: FlintSessionStateStoring {
    var active: FlintActiveSession?
    var selection: FamilyActivitySelection?
    var sessionSelections: [String: FamilyActivitySelection] = [:]
    var rejectNextSave = false

    func loadActiveSession() -> FlintActiveSession? { active }
    func hasActiveSessionRecord() -> Bool { active != nil }
    func saveActiveSession(_ session: FlintActiveSession) {
        if rejectNextSave {
            rejectNextSave = false
            return
        }
        active = session
    }
    func clearActiveSession() { active = nil }
    func saveSelection(_ selection: FamilyActivitySelection) { self.selection = selection }
    func loadSelection() -> FamilyActivitySelection? { selection }
    func saveSessionSelection(_ selection: FamilyActivitySelection, sessionID: String) {
        sessionSelections[sessionID] = selection
    }
    func loadSessionSelection(sessionID: String) -> FamilyActivitySelection? { sessionSelections[sessionID] }
    func clearSessionSelection() { sessionSelections.removeAll() }
    func isProtectionStateReadable() -> Bool { true }
}
#endif
