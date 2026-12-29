import XCTest
import SwiftUI
import UIKit
import CryptoKit
import FamilyControls
import ManagedSettings
import DeviceActivity
@testable import Flint
@testable import FlintCore

/// Unit and 375pt AX5 layout acceptance suite (`TYP-U01..TYP-U08`) for Wave 4 #4:
/// Opt-In Typing-Challenge Friction for Harder Early Stop (`foqos#529`).
/// Uses fake OS seams and `UIHostingController` measurement only — never boots a simulator or
/// claims physical-device Screen Time proof.
final class FlintHarderTypingChallengeTests: XCTestCase {

    private var shield: TypingFakeShield!
    private var registrar: TypingFakeRegistrar!
    private var store: TypingFakeStore!
    private var clock: TypingFakeClock!
    private var preferences: FlintTestPreferences!
    private var defaults: UserDefaults!
    private var ledgerDirectory: URL!

    override func setUp() {
        super.setUp()
        shield = TypingFakeShield()
        registrar = TypingFakeRegistrar()
        store = TypingFakeStore()
        clock = TypingFakeClock()
        preferences = FlintTestPreferences()
        defaults = preferences.defaults
        ledgerDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("flint-typing-challenge-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: ledgerDirectory)
        preferences.finish()
        super.tearDown()
    }

    private func makeController() -> FlintSessionController {
        let storeRef = self.store!
        let defaultsRef = self.defaults
        let dir = self.ledgerDirectory!
        let flintClock = clock.flintClock
        let env = FlintSessionEnvironment(
            store: { storeRef },
            shield: shield,
            webRestrictions: TypingNoWebRestrictions(),
            registrar: registrar,
            isAuthorized: { true },
            clock: flintClock,
            healthDefaults: { defaultsRef },
            ledger: {
                FlintProtectionLedger(
                    directory: dir,
                    clock: flintClock,
                    initializedMarker: { nil },
                    setInitializedMarker: { _ in },
                    migrate: { $0.importLegacyPass(.absent, at: $1) }
                )
            },
            publishStatus: {},
            transitionLock: { FlintSessionTransitionLock(directory: dir, timeout: 0.15) },
            monitorLockTimeout: 1,
            wait: { [unowned self] in self.clock.advance($0) },
            reconcileEmergencyPass: { true },
            prepareNewSession: { _ in .success(()) },
            recoveryGate: { .enforcing },
            captureRemovalGuard: { false },
            removalGuardOffPending: { false },
            reconcileRemovalGuard: {}
        )
        return FlintSessionController(environment: env)
    }

    private func token<Token: Decodable>(_ sentinel: String) throws -> Token {
        let data = try JSONSerialization.data(
            withJSONObject: ["data": Data(sentinel.utf8).base64EncodedString()]
        )
        return try JSONDecoder().decode(Token.self, from: data)
    }

    private func makeSelection(apps: [String] = ["app.social"]) throws -> FamilyActivitySelection {
        var selection = FamilyActivitySelection()
        selection.applicationTokens = try Set(apps.map { try token($0) as ApplicationToken })
        return selection
    }

    // MARK: - TYP-U01: Phrase pool bounds & local purity

    func testTYPU01_PhrasePoolBoundsLocalPurityAndDeterministicRNG() {
        let pool = FlintTypingChallenge.phrases
        XCTAssertGreaterThanOrEqual(pool.count, 16)
        XCTAssertEqual(Set(pool).count, pool.count, "Bundled phrases must be unique")

        for phrase in pool {
            XCTAssertFalse(phrase.isEmpty)
            XCTAssertEqual(phrase, phrase.trimmingCharacters(in: .whitespacesAndNewlines))
            XCTAssertTrue(
                FlintTypingChallenge.phraseLengthRange.contains(phrase.count),
                "Phrase length \(phrase.count) outside 48...80: \(phrase)"
            )
            XCTAssertTrue(phrase.allSatisfy(\.isASCII), "Phrase must be plain ASCII: \(phrase)")
            XCTAssertFalse(phrase.contains("'"), "Avoid contractions for clean Dictation matching: \(phrase)")
            XCTAssertFalse(phrase.contains(where: \.isNumber), "Avoid digits for clean Dictation matching: \(phrase)")
            XCTAssertTrue(FlintTypingChallenge.matches(input: phrase, target: phrase))
        }

        var rngA = TypingSeededRNG(seed: 42)
        var rngB = TypingSeededRNG(seed: 42)
        let firstA = FlintTypingChallenge.nextPhrase(using: &rngA)
        let firstB = FlintTypingChallenge.nextPhrase(using: &rngB)
        XCTAssertEqual(firstA, firstB)
        XCTAssertTrue(pool.contains(firstA))

        var excludeRNG = TypingSeededRNG(seed: 42)
        for _ in 0..<20 {
            let next = FlintTypingChallenge.nextPhrase(using: &excludeRNG, excluding: firstA)
            XCTAssertNotEqual(next, firstA)
            XCTAssertTrue(pool.contains(next))
        }
    }

    // MARK: - TYP-U02: Exact match & smart-punctuation normalization

    func testTYPU02_ExactMatchSmartPunctuationNormalizationAndLiveStatus() {
        let target = FlintTypingChallenge.phrases[0]
        XCTAssertTrue(FlintTypingChallenge.matches(input: target, target: target))
        XCTAssertTrue(FlintTypingChallenge.matches(input: target.uppercased(), target: target))
        XCTAssertTrue(FlintTypingChallenge.matches(input: "  \n \(target)  \t ", target: target))

        let nbspInput = target.replacingOccurrences(of: " ", with: "\u{00A0}")
        XCTAssertTrue(FlintTypingChallenge.matches(input: nbspInput, target: target))

        let multiSpace = target.replacingOccurrences(of: " ", with: "   ")
        XCTAssertTrue(FlintTypingChallenge.matches(input: multiSpace, target: target))

        // Smart quotes, curly apostrophes, and en/em dashes normalize cleanly to ASCII.
        let punctuationTarget = "It's \"calm\" - step back."
        let smartInput = "  IT\u{2019}S \u{201C}CALM\u{201D}\u{00A0}\u{2014}  step\nback. "
        XCTAssertEqual(
            FlintTypingChallenge.normalize(smartInput),
            FlintTypingChallenge.normalize(punctuationTarget)
        )
        XCTAssertTrue(FlintTypingChallenge.matches(input: smartInput, target: punctuationTarget))
        XCTAssertTrue(FlintTypingChallenge.matches(
            input: "It\u{2018}s \u{201D}calm\u{201C} \u{2013} step back.",
            target: punctuationTarget
        ))

        // Missing word, altered word, truncated prefix, extra word, or empty target must fail.
        XCTAssertFalse(FlintTypingChallenge.matches(input: String(target.dropLast()), target: target))
        XCTAssertFalse(FlintTypingChallenge.matches(input: target + " now", target: target))
        XCTAssertFalse(FlintTypingChallenge.matches(
            input: target.replacingOccurrences(of: "early", with: "soon"),
            target: target
        ))
        XCTAssertFalse(FlintTypingChallenge.matches(input: "", target: target))
        XCTAssertFalse(FlintTypingChallenge.matches(input: "anything", target: "   "))

        // Live status transitions
        XCTAssertEqual(
            FlintTypingChallenge.status(input: "", target: target),
            .empty(totalCharacters: target.count)
        )
        XCTAssertEqual(
            FlintTypingChallenge.status(input: "   ", target: target).message,
            "0 of \(target.count) characters"
        )
        let prefix = String(target.prefix(12))
        XCTAssertEqual(
            FlintTypingChallenge.status(input: prefix, target: target),
            .inProgress(remainingCharacters: target.count - prefix.count)
        )
        XCTAssertEqual(
            FlintTypingChallenge.status(input: "wrong words", target: target),
            .mismatch
        )
        XCTAssertEqual(
            FlintTypingChallenge.status(input: "wrong words", target: target).message,
            "Doesn’t match yet. Check your wording."
        )
        XCTAssertEqual(
            FlintTypingChallenge.status(input: target, target: target),
            .matched
        )
        XCTAssertEqual(
            FlintTypingChallenge.status(input: target, target: target).message,
            "Phrase matched. You can end the session now."
        )
    }

    // MARK: - TYP-U03: FlintActiveSession freeze & Codable backwards compatibility

    func testTYPU03_ActiveSessionFreezeBackwardsCompatibilityAndCommitmentPreservation() throws {
        let controller = makeController()
        let selection = try makeSelection()

        // Harder + typingChallenge: true freezes true onto FlintActiveSession.
        let harderOn = try controller.startBlockNow(
            selection: selection,
            duration: 30 * 60,
            breakLevel: .harder,
            origin: .appUI,
            confirmed: true,
            typingChallenge: true
        )
        XCTAssertEqual(harderOn.typingChallenge, true)
        XCTAssertTrue(harderOn.requiresTypingChallenge)

        // Extending an active Harder typing-challenge session preserves frozen typingChallenge == true.
        let extendOutcome = controller.extendActiveSession(expectedSessionID: harderOn.id, additionalMinutes: 15)
        guard case let .extended(extendedSession, _, _) = extendOutcome else {
            return XCTFail("Expected Harder typing-challenge session extension to succeed, got \(extendOutcome)")
        }
        XCTAssertEqual(extendedSession.typingChallenge, true)
        XCTAssertTrue(extendedSession.requiresTypingChallenge)

        // Checkpointing, rearming, and clock-rearming preserve frozen typingChallenge == true.
        XCTAssertEqual(extendedSession.checkpointed(clock: clock.flintClock).typingChallenge, true)
        XCTAssertEqual(extendedSession.observingPomodoroPhase(1).typingChallenge, true)
        XCTAssertEqual(extendedSession.withClockRearmCount(2).typingChallenge, true)

        // Finish Harder session, then verify Easy and Hardcore always freeze nil even if true is passed.
        clock.advance(45 * 60 + 1)
        controller.finishIfExpired()

        let easySession = try controller.startBlockNow(
            selection: selection,
            duration: 20 * 60,
            breakLevel: .easy,
            origin: .appUI,
            confirmed: true,
            typingChallenge: true
        )
        XCTAssertNil(easySession.typingChallenge)
        XCTAssertFalse(easySession.requiresTypingChallenge)

        let hardcoreSession = try controller.startBlockNow(
            selection: selection,
            duration: 20 * 60,
            breakLevel: .hardcore,
            origin: .appUI,
            confirmed: true,
            typingChallenge: true
        )
        XCTAssertNil(hardcoreSession.typingChallenge)
        XCTAssertFalse(hardcoreSession.requiresTypingChallenge)

        // Harder with typingChallenge: false freezes nil.
        clock.advance(20 * 60 + 1)
        controller.finishIfExpired()
        let harderOff = try controller.startBlockNow(
            selection: selection,
            duration: 20 * 60,
            breakLevel: .harder,
            origin: .appUI,
            confirmed: true,
            typingChallenge: false
        )
        XCTAssertNil(harderOff.typingChallenge)
        XCTAssertFalse(harderOff.requiresTypingChallenge)

        // Legacy JSON without `typingChallenge` decodes cleanly as nil (false).
        let legacyJSON = """
        {
          "id": "legacy-session-1",
          "name": "Focus",
          "startedAt": 700000000,
          "endsAt": 700001800,
          "breakLevel": "harder",
          "monitorName": "flint.session.legacy"
        }
        """
        let decoded = try JSONDecoder().decode(FlintActiveSession.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(decoded.id, "legacy-session-1")
        XCTAssertEqual(decoded.breakLevel, .harder)
        XCTAssertNil(decoded.typingChallenge)
        XCTAssertFalse(decoded.requiresTypingChallenge)
    }

    // MARK: - TYP-U04: Mid-session disable lock

    func testTYPU04_MidSessionDisableLockAndDefaultOffPreference() {
        XCTAssertFalse(FlintTypingChallengePreference.isEnabled(in: defaults))

        let now = Date()
        let harderLocked = FlintActiveSession(
            id: "harder-locked",
            name: "Focus",
            startedAt: now,
            endsAt: now.addingTimeInterval(1800),
            breakLevel: .harder,
            monitorName: "flint.session.1",
            typingChallenge: true
        )
        let harderUnlocked = FlintActiveSession(
            id: "harder-unlocked",
            name: "Focus",
            startedAt: now,
            endsAt: now.addingTimeInterval(1800),
            breakLevel: .harder,
            monitorName: "flint.session.2",
            typingChallenge: nil
        )
        let easySession = FlintActiveSession(
            id: "easy",
            name: "Focus",
            startedAt: now,
            endsAt: now.addingTimeInterval(1800),
            breakLevel: .easy,
            monitorName: "flint.session.3",
            typingChallenge: nil
        )
        let hardcoreSession = FlintActiveSession(
            id: "hardcore",
            name: "Focus",
            startedAt: now,
            endsAt: now.addingTimeInterval(1800),
            breakLevel: .hardcore,
            monitorName: "flint.session.4",
            typingChallenge: nil
        )

        XCTAssertFalse(FlintTypingChallengePreference.canDisable(activeSession: harderLocked))
        XCTAssertTrue(FlintTypingChallengePreference.canDisable(activeSession: nil))
        XCTAssertTrue(FlintTypingChallengePreference.canDisable(activeSession: harderUnlocked))
        XCTAssertTrue(FlintTypingChallengePreference.canDisable(activeSession: easySession))
        XCTAssertTrue(FlintTypingChallengePreference.canDisable(activeSession: hardcoreSession))

        // Enabling while idle works; disabling while locked is refused without mutating preference.
        XCTAssertTrue(FlintTypingChallengePreference.setEnabled(true, activeSession: nil, in: defaults))
        XCTAssertTrue(FlintTypingChallengePreference.isEnabled(in: defaults))
        XCTAssertFalse(FlintTypingChallengePreference.setEnabled(false, activeSession: harderLocked, in: defaults))
        XCTAssertTrue(FlintTypingChallengePreference.isEnabled(in: defaults))

        // Once the session ends (idle), disabling succeeds cleanly.
        XCTAssertTrue(FlintTypingChallengePreference.setEnabled(false, activeSession: nil, in: defaults))
        XCTAssertFalse(FlintTypingChallengePreference.isEnabled(in: defaults))
    }

    // MARK: - TYP-U05: Strict non-interference with Hardcore, Pro cooldowns, Easy & Emergency Pass

    @MainActor
    func testTYPU05_StrictNonInterferenceWithHardcoreWaitMathEasyAndEmergencyPass() throws {
        let controller = makeController()
        let selection = try makeSelection()

        // 1. Harder wait math is NEVER shortened: persisted 60s wait still governs before stop succeeds.
        let harder = try controller.startBlockNow(
            selection: selection,
            duration: 30 * 60,
            breakLevel: .harder,
            origin: .appUI,
            confirmed: true,
            typingChallenge: true
        )
        XCTAssertEqual(harder.typingChallenge, true)

        let firstWait = controller.requestStop(route: .manualStop, confirmed: false)
        guard case let .waiting(remaining) = firstWait else {
            return XCTFail("Expected Harder wait, got \(firstWait)")
        }
        XCTAssertEqual(remaining, FlintProtectionPolicy.harderWait(forCount: 0), accuracy: 1.0)

        // Premature confirmed stop before 60s still waits.
        clock.advance(30)
        let premature = controller.requestStop(route: .manualStop, confirmed: true)
        guard case let .waiting(stillLeft) = premature else {
            return XCTFail("Expected premature confirm to keep waiting, got \(premature)")
        }
        XCTAssertGreaterThan(stillLeft, 25)

        // After full 60s wait, confirmed stop succeeds cleanly.
        clock.advance(31)
        XCTAssertEqual(controller.requestStop(route: .manualStop, confirmed: false), .readyToConfirm)
        XCTAssertEqual(controller.requestStop(route: .manualStop, confirmed: true), .stopped)
        XCTAssertNil(controller.activeSession)

        // 2. Hardcore early stop remains strictly denied even if typingChallenge: true is passed.
        let hardcore = try controller.startBlockNow(
            selection: selection,
            duration: 30 * 60,
            breakLevel: .hardcore,
            origin: .appUI,
            confirmed: true,
            typingChallenge: true
        )
        XCTAssertNil(hardcore.typingChallenge)
        let hardcoreStop = controller.requestStop(route: .manualStop, confirmed: true)
        guard case .denied = hardcoreStop else {
            return XCTFail("Hardcore must remain denied, got \(hardcoreStop)")
        }

        // 3. Easy stops immediately without typing challenge.
        clock.advance(30 * 60 + 1)
        controller.finishIfExpired()
        let easy = try controller.startBlockNow(
            selection: selection,
            duration: 20 * 60,
            breakLevel: .easy,
            origin: .appUI,
            confirmed: true,
            typingChallenge: true
        )
        XCTAssertNil(easy.typingChallenge)
        XCTAssertEqual(controller.requestStop(route: .manualStop, confirmed: true), .stopped)

        // 4. SessionViewModel stop preview & activeRequiresTypingChallenge reflect frozen state only.
        let vmLocked = SessionViewModel(initialSession: harder, observeLifecycle: false)
        XCTAssertTrue(vmLocked.activeRequiresTypingChallenge)
        let vmEasy = SessionViewModel(initialSession: easy, observeLifecycle: false)
        XCTAssertFalse(vmEasy.activeRequiresTypingChallenge)
        let vmHardcore = SessionViewModel(initialSession: hardcore, observeLifecycle: false)
        XCTAssertFalse(vmHardcore.activeRequiresTypingChallenge)

        XCTAssertEqual(
            SessionViewModel.harderStopPreview(waitMinutes: 1, requiresTypingChallenge: true),
            "Wait 1 minute, then type a short phrase to end early."
        )
        XCTAssertEqual(
            SessionViewModel.harderStopPreview(waitMinutes: 5, requiresTypingChallenge: true),
            "Wait 5 minutes, then type a short phrase to end early."
        )
        XCTAssertEqual(
            SessionViewModel.harderStopPreview(waitMinutes: 5, requiresTypingChallenge: false),
            "Wait 5 minutes, then confirm End early."
        )
    }

    // MARK: - TYP-U06: NoPasteTextView paste/drop rejection

    @MainActor
    func testTYPU06_NoPasteTextViewRejectsPasteAndDropWhilePreservingAssistiveDefaults() {
        let textView = NoPasteUITextView(frame: CGRect(x: 0, y: 0, width: 335, height: 88), textContainer: nil)

        XCTAssertFalse(textView.canPerformAction(#selector(UIResponderStandardEditActions.paste(_:)), withSender: nil))
        XCTAssertFalse(textView.canPerformAction(#selector(UIResponderStandardEditActions.pasteAndMatchStyle(_:)), withSender: nil))
        XCTAssertFalse(textView.canPerformAction(NSSelectorFromString("pasteAndGo:"), withSender: nil))
        XCTAssertFalse(textView.canPerformAction(NSSelectorFromString("pasteAndSearch:"), withSender: nil))
        XCTAssertFalse(textView.canPerformAction(NSSelectorFromString("newFromPasteboard:"), withSender: nil))
        XCTAssertNil(textView.pasteConfiguration)

        // Direct paste(_:), pasteAndMatchStyle(_:), and paste(itemProviders:) must not alter text.
        textView.text = "typed"
        textView.paste(nil)
        textView.pasteAndMatchStyle(nil)
        textView.paste(itemProviders: [NSItemProvider(object: "pasted" as NSString)])
        XCTAssertEqual(textView.text, "typed")

        // Drop delegate cancels drag-and-drop insertion.
        XCTAssertNotNil(textView.textDropDelegate)
        let dropRequest = TypingFakeTextDropRequest(position: textView.beginningOfDocument)
        let proposal = textView.textDroppableView(textView, proposalForDrop: dropRequest)
        XCTAssertEqual(proposal.operation, .cancel)

        // Input attributes preserve fair typing, VoiceOver, Switch Control, and Dictation.
        XCTAssertEqual(textView.autocorrectionType, .no)
        XCTAssertEqual(textView.smartQuotesType, .no)
        XCTAssertEqual(textView.smartDashesType, .no)
        XCTAssertEqual(textView.spellCheckingType, .no)
        XCTAssertEqual(textView.accessibilityLabel, "Typing check input")
        XCTAssertEqual(textView.accessibilityHint, "Type or dictate the shown phrase. Paste is disabled.")
    }

    // MARK: - TYP-U07: Transition-only VoiceOver match announcement

    func testTYPU07_TransitionOnlyVoiceOverMatchAnnouncement() {
        XCTAssertNil(FlintTypingChallenge.matchAnnouncement(wasMatched: false, isMatched: false))
        XCTAssertEqual(
            FlintTypingChallenge.matchAnnouncement(wasMatched: false, isMatched: true),
            "Phrase matched. End session early is now available."
        )
        XCTAssertNil(FlintTypingChallenge.matchAnnouncement(wasMatched: true, isMatched: true))
        XCTAssertNil(FlintTypingChallenge.matchAnnouncement(wasMatched: true, isMatched: false))

        var gate = FlintTypingChallengeAnnouncementGate()
        // Keystrokes while unmatched stay completely silent.
        for _ in 0..<10 {
            XCTAssertNil(gate.update(isMatched: false))
        }
        // Single announcement on false -> true.
        XCTAssertEqual(
            gate.update(isMatched: true),
            "Phrase matched. End session early is now available."
        )
        // Staying matched stays silent.
        XCTAssertNil(gate.update(isMatched: true))
        XCTAssertNil(gate.update(isMatched: true))
        // Editing back to unmatched stays silent.
        XCTAssertNil(gate.update(isMatched: false))
        // Re-matching announces once again.
        XCTAssertEqual(
            gate.update(isMatched: true),
            "Phrase matched. End session early is now available."
        )
    }

    // MARK: - TYP-U08: 375pt Light & Dark Default + AX5 layout measurement & contrast check

    @MainActor
    private func measure<V: View>(
        _ view: V,
        width: CGFloat,
        type: DynamicTypeSize,
        colorScheme: ColorScheme
    ) -> CGSize {
        let host = UIHostingController(
            rootView: view
                .environment(\.colorScheme, colorScheme)
                .dynamicTypeSize(type)
        )
        host.overrideUserInterfaceStyle = colorScheme == .light ? .light : .dark
        return host.sizeThatFits(in: CGSize(width: width, height: 2_400))
    }

    @MainActor
    func testTYPU08_375ptLightDarkDefaultAndAX5LayoutAndControlsMinHeight() {
        let width: CGFloat = 375
        let phrase = FlintTypingChallenge.phrases[1]
        let now = Date()
        let lockedSession = FlintActiveSession(
            id: "locked-layout",
            name: "Focus",
            startedAt: now,
            endsAt: now.addingTimeInterval(1800),
            breakLevel: .harder,
            monitorName: "flint.session.layout",
            typingChallenge: true
        )

        for scheme in [ColorScheme.light, .dark] {
            // 1. HarderTypingChallengeView in empty, mismatch, and matched states.
            for initialInput in ["", "wrong wording", phrase] {
                let challengeView = HarderTypingChallengeView(
                    phrase: phrase,
                    initialInput: initialInput,
                    onBack: {},
                    onConfirmStop: {}
                )
                let regular = measure(challengeView, width: width, type: .large, colorScheme: scheme)
                let ax5 = measure(challengeView, width: width, type: .accessibility5, colorScheme: scheme)
                XCTAssertLessThanOrEqual(regular.width, width + 0.5)
                XCTAssertLessThanOrEqual(ax5.width, width + 0.5)
                XCTAssertGreaterThan(regular.height, 200)
                XCTAssertGreaterThan(ax5.height, 200)
            }

            // 2. HarderTypingChallengeSetting in idle & locked states.
            for active in [nil, lockedSession] {
                let settingCard = HarderTypingChallengeSetting(activeSession: active)
                let regular = measure(settingCard, width: width - 32, type: .large, colorScheme: scheme)
                let ax5 = measure(settingCard, width: width - 32, type: .accessibility5, colorScheme: scheme)
                XCTAssertLessThanOrEqual(regular.width, width - 32 + 0.5)
                XCTAssertLessThanOrEqual(ax5.width, width - 32 + 0.5)
                XCTAssertGreaterThanOrEqual(regular.height, 44)
                XCTAssertGreaterThan(ax5.height, regular.height)
            }

            // 3. Action controls meet >= 44pt minimum touch height across Default & AX5.
            let backButton = Button("I’m good, go back") {}.buttonStyle(BoneButtonStyle())
            let stopButton = Button("End session early") {}.buttonStyle(QuietButtonStyle(color: FlintBrand.bone))
            for type in [DynamicTypeSize.large, .accessibility5] {
                let backSize = measure(backButton, width: width - 40, type: type, colorScheme: scheme)
                let stopSize = measure(stopButton, width: width - 40, type: type, colorScheme: scheme)
                XCTAssertGreaterThanOrEqual(backSize.height, 44)
                XCTAssertGreaterThanOrEqual(stopSize.height, 44)
                XCTAssertLessThanOrEqual(backSize.width, width - 40 + 0.5)
                XCTAssertLessThanOrEqual(stopSize.width, width - 40 + 0.5)
            }
        }
    }

    // MARK: - v2 Anti-Bypass & Entry-Point Parity Regression Tests

    func testTYPU09_DominatingHarderReplacementPreservesTypingChallengeAndHardcoreClearsIt() throws {
        let controller = makeController()
        let selection = try makeSelection(apps: ["app.social"])
        let broaderSelection = try makeSelection(apps: ["app.social", "app.video"])

        // 1. Start a Harder session with typingChallenge == true.
        let initial = try controller.startBlockNow(
            selection: selection,
            duration: 30 * 60,
            breakLevel: .harder,
            origin: .appUI,
            confirmed: true,
            typingChallenge: true
        )
        XCTAssertEqual(initial.typingChallenge, true)
        XCTAssertTrue(initial.requiresTypingChallenge)

        // 2. Dominating Harder-to-Harder replacement with typingChallenge: false MUST carry forward true.
        let replacedHarder = try controller.startBlockNow(
            selection: broaderSelection,
            duration: 45 * 60,
            breakLevel: .harder,
            source: .shortcut,
            origin: .shortcut,
            replacing: true,
            confirmed: true,
            replacementConfirmed: true,
            typingChallenge: false
        )
        XCTAssertNotEqual(replacedHarder.id, initial.id)
        XCTAssertEqual(replacedHarder.breakLevel, .harder)
        XCTAssertEqual(replacedHarder.typingChallenge, true)
        XCTAssertTrue(replacedHarder.requiresTypingChallenge)
        XCTAssertEqual(controller.activeSession?.typingChallenge, true)

        // 3. Dominating Harder-to-Hardcore replacement MUST set typingChallenge == nil.
        let replacedHardcore = try controller.startBlockNow(
            selection: broaderSelection,
            duration: 60 * 60,
            breakLevel: .hardcore,
            origin: .appUI,
            replacing: true,
            confirmed: true,
            replacementConfirmed: true,
            typingChallenge: true
        )
        XCTAssertNotEqual(replacedHardcore.id, replacedHarder.id)
        XCTAssertEqual(replacedHardcore.breakLevel, .hardcore)
        XCTAssertNil(replacedHardcore.typingChallenge)
        XCTAssertFalse(replacedHardcore.requiresTypingChallenge)

        // 4. After natural expiry of a Harder typing-challenge session, a fresh Harder start with
        //    typingChallenge: false must NOT inherit stale typingChallenge state.
        clock.advance(60 * 60 + 1)
        controller.finishIfExpired()
        let secondHarderOn = try controller.startBlockNow(
            selection: selection,
            duration: 20 * 60,
            breakLevel: .harder,
            origin: .appUI,
            confirmed: true,
            typingChallenge: true
        )
        XCTAssertEqual(secondHarderOn.typingChallenge, true)

        clock.advance(20 * 60 + 1)
        controller.finishIfExpired()
        let freshHarderOff = try controller.startBlockNow(
            selection: selection,
            duration: 20 * 60,
            breakLevel: .harder,
            origin: .appUI,
            confirmed: true,
            typingChallenge: false
        )
        XCTAssertNil(freshHarderOff.typingChallenge)
        XCTAssertFalse(freshHarderOff.requiresTypingChallenge)
    }

    func testTYPU10_ShortcutsAndFocusFilterHarderStartsHonorTypingChallengePreference() throws {
        let priorValue = UserDefaults.standard.object(forKey: FlintTypingChallengePreference.key)
        defer {
            if let priorValue {
                UserDefaults.standard.set(priorValue, forKey: FlintTypingChallengePreference.key)
            } else {
                UserDefaults.standard.removeObject(forKey: FlintTypingChallengePreference.key)
            }
        }

        let controller = makeController()
        let selection = try makeSelection(apps: ["app.social"])
        let harderRequest = FlintSessionRequest(
            appGroupID: nil,
            durationMinutes: 25,
            breakLevel: .harder,
            name: "Focus"
        )
        let easyRequest = FlintSessionRequest(
            appGroupID: nil,
            durationMinutes: 25,
            breakLevel: .easy,
            name: "Focus"
        )
        let focusFilter = FocusFilterController(
            controller: controller,
            selectionResolver: { _ in selection },
            prepareRecovery: { _ in .success(()) },
            acknowledgeOff: { _ in .success(()) }
        )

        // 1. Preference OFF: Shortcuts and Focus Filter Harder starts freeze nil.
        FlintTypingChallengePreference.setEnabled(false)
        let shortcutOff = try FlintShortcutsRunner.start(
            harderRequest,
            confirmed: true,
            controller: controller,
            selectionResolver: { _ in selection }
        )
        XCTAssertNil(shortcutOff.typingChallenge)
        XCTAssertFalse(shortcutOff.requiresTypingChallenge)

        clock.advance(25 * 60 + 1)
        controller.finishIfExpired()

        XCTAssertTrue(focusFilter.activate(harderRequest))
        XCTAssertEqual(controller.activeSession?.breakLevel, .harder)
        XCTAssertNil(controller.activeSession?.typingChallenge)
        XCTAssertEqual(controller.activeSession?.requiresTypingChallenge, false)

        clock.advance(25 * 60 + 1)
        controller.finishIfExpired()
        focusFilter.deactivate()

        // 2. Preference ON: Shortcuts and Focus Filter Harder starts freeze typingChallenge == true.
        FlintTypingChallengePreference.setEnabled(true)
        let shortcutOn = try FlintShortcutsRunner.start(
            harderRequest,
            confirmed: true,
            controller: controller,
            selectionResolver: { _ in selection }
        )
        XCTAssertEqual(shortcutOn.typingChallenge, true)
        XCTAssertTrue(shortcutOn.requiresTypingChallenge)

        // Even if preference is flipped off externally, dominating Shortcuts Harder replacement
        // over an active Harder typing-challenge session keeps typingChallenge == true.
        FlintTypingChallengePreference.setEnabled(false)
        let preparedReplacement = try FlintShortcutsRunner.prepare(
            FlintSessionRequest(appGroupID: nil, durationMinutes: 40, breakLevel: .harder, name: "Focus"),
            replacing: true,
            controller: controller,
            selectionResolver: { _ in selection },
            pinStorageState: { .notSet }
        )
        let shortcutReplacement = try FlintShortcutsRunner.start(
            preparedReplacement,
            confirmed: true,
            replacementConfirmed: true,
            controller: controller,
            pinStorageState: { .notSet }
        )
        XCTAssertNotEqual(shortcutReplacement.id, shortcutOn.id)
        XCTAssertEqual(shortcutReplacement.typingChallenge, true)
        XCTAssertTrue(shortcutReplacement.requiresTypingChallenge)

        clock.advance(40 * 60 + 1)
        controller.finishIfExpired()

        FlintTypingChallengePreference.setEnabled(true)
        XCTAssertTrue(focusFilter.activate(harderRequest))
        XCTAssertEqual(controller.activeSession?.breakLevel, .harder)
        XCTAssertEqual(controller.activeSession?.typingChallenge, true)
        XCTAssertEqual(controller.activeSession?.requiresTypingChallenge, true)

        // 3. Preference ON still keeps Easy starts at typingChallenge == nil across both entry points.
        clock.advance(25 * 60 + 1)
        controller.finishIfExpired()
        focusFilter.deactivate()

        let shortcutEasy = try FlintShortcutsRunner.start(
            easyRequest,
            confirmed: true,
            controller: controller,
            selectionResolver: { _ in selection }
        )
        XCTAssertNil(shortcutEasy.typingChallenge)

        clock.advance(25 * 60 + 1)
        controller.finishIfExpired()

        XCTAssertTrue(focusFilter.activate(easyRequest))
        XCTAssertEqual(controller.activeSession?.breakLevel, .easy)
        XCTAssertNil(controller.activeSession?.typingChallenge)
    }
}

// MARK: - Local Test Doubles

private struct TypingSeededRNG: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) {
        self.state = seed == 0 ? 0x9E37_79B9_7F4A_7C15 : seed
    }

    mutating func next() -> UInt64 {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return state
    }
}

private final class TypingFakeClock {
    var now = Date(timeIntervalSince1970: 1_750_000_000)
    var monotonic: TimeInterval = 50_000
    var bootID: String? = "boot-typing-1"

    var flintClock: FlintClock {
        FlintClock(
            now: { self.now },
            monotonic: { self.monotonic },
            bootSessionID: { self.bootID },
            calendar: {
                var cal = Calendar(identifier: .gregorian)
                cal.timeZone = TimeZone(secondsFromGMT: 0)!
                return cal
            }
        )
    }

    func advance(_ seconds: TimeInterval) {
        now = now.addingTimeInterval(seconds)
        monotonic += seconds
    }
}

private final class TypingFakeShield: FlintSessionShielding {
    var applied = false

    func counts(of selection: FamilyActivitySelection) -> FlintSelectionCounts {
        FlintSelectionCounts(
            applications: selection.applicationTokens.count,
            categories: selection.categoryTokens.count,
            webDomains: selection.webDomainTokens.count
        )
    }

    func targets(of selection: FamilyActivitySelection) -> FlintSessionTargets {
        FlintSessionTargets(
            applications: Set(selection.applicationTokens.map { AnyHashable($0) }),
            categories: Set(selection.categoryTokens.map { AnyHashable($0) }),
            webDomains: Set(selection.webDomainTokens.map { AnyHashable($0) })
        )
    }

    func fingerprint(of selection: FamilyActivitySelection) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = (try? encoder.encode(selection)) ?? Data()
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    func applyBlockList(_ selection: FamilyActivitySelection) throws {
        applied = true
    }

    func applyAllowList(_ selection: FamilyActivitySelection) throws {
        applied = true
    }

    func clear() {
        applied = false
    }

    func retainsAppliedSettings() -> Bool {
        applied
    }
}

private final class TypingNoWebRestrictions: FlintSessionWebRestricting {
    func prepareReplacement(_ session: FlintActiveSession, replacing previous: FlintActiveSession?, clock: FlintClock) -> Bool { true }
    func reconcile(_ session: FlintActiveSession, clock: FlintClock) {}
}

private final class TypingFakeRegistrar: FlintSessionActivityRegistering {
    var registered: Set<String> = []

    func startMonitoring(_ name: String, plan: FlintSessionAutoClearPlan) throws {
        registered.insert(name)
    }

    func stopMonitoring(_ names: [String]) {
        for name in names { registered.remove(name) }
    }

    func registeredActivityNames() -> Set<String> {
        registered
    }
}

private final class TypingFakeStore: FlintSessionStateStoring {
    var session: FlintActiveSession?
    var pickerSelection: FamilyActivitySelection?
    var frozenSelection: (id: String, selection: FamilyActivitySelection)?

    func loadActiveSession() -> FlintActiveSession? { session }
    func hasActiveSessionRecord() -> Bool { session != nil }
    func saveActiveSession(_ session: FlintActiveSession) { self.session = session }
    func clearActiveSession() { session = nil }
    func saveSelection(_ selection: FamilyActivitySelection) { pickerSelection = selection }
    func loadSelection() -> FamilyActivitySelection? { pickerSelection }
    func saveSessionSelection(_ selection: FamilyActivitySelection, sessionID: String) {
        frozenSelection = (sessionID, selection)
    }
    func loadSessionSelection(sessionID: String) -> FamilyActivitySelection? {
        frozenSelection?.id == sessionID ? frozenSelection?.selection : nil
    }
    func clearSessionSelection() { frozenSelection = nil }
    func sessionSelectionOwner() -> String? { frozenSelection?.id }
}

@MainActor
private final class TypingFakeDropSession: NSObject, UIDropSession {
    nonisolated let progress: Progress = Progress(totalUnitCount: 1)
    var localDragSession: UIDragSession? { nil }
    var progressIndicatorStyle: UIDropSessionProgressIndicatorStyle = .none
    var items: [UIDragItem] { [] }
    var allowsMoveOperation: Bool { false }
    var isRestrictedToDraggingApplication: Bool { false }

    func location(in view: UIView) -> CGPoint { .zero }
    func hasItemsConforming(toTypeIdentifiers typeIdentifiers: [String]) -> Bool { false }
    func canLoadObjects(ofClass aClass: NSItemProviderReading.Type) -> Bool { false }
    func loadObjects(
        ofClass aClass: NSItemProviderReading.Type,
        completion: @escaping ([NSItemProviderReading]) -> Void
    ) -> Progress {
        completion([])
        return progress
    }
}

@MainActor
private final class TypingFakeTextDropRequest: NSObject, UITextDropRequest {
    let dropPosition: UITextPosition
    let suggestedProposal: UITextDropProposal = UITextDropProposal(operation: .copy)
    let isSameView: Bool = false
    let dropSession: UIDropSession = TypingFakeDropSession()

    init(position: UITextPosition) {
        self.dropPosition = position
        super.init()
    }
}
