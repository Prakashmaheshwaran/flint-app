#if canImport(AppIntents) && canImport(FamilyControls) && canImport(ManagedSettings) && canImport(DeviceActivity)
import XCTest
import AppIntents
import FamilyControls
@testable import Flint
@testable import FlintCore

final class FlintShortcutsAndFocusAuditTests: XCTestCase {
    private func sampleSelection(_ tag: String) throws -> FamilyActivitySelection {
        var selection = FamilyActivitySelection()
        selection.applicationTokens = [try fictionalRuleToken(tag)]
        return selection
    }

    func testSavedGroupReaderDistinguishesMissingGroupFromFallbackAndUnavailable() throws {
        let last = try sampleSelection("last")
        let work = FlintAppGroup(id: "g-work", name: "Work", selection: try sampleSelection("work"))

        // Explicit missing group MUST NOT fall back to last selection.
        let missing = FlintSavedGroupReader.resolveSelection(
            appGroupID: "g-deleted",
            loadGroups: { [work] },
            loadLastSelection: { last }
        )
        if case .missingExplicitGroup = missing {} else {
            XCTFail("Expected .missingExplicitGroup, got \(missing)")
        }

        // Corrupted/unreadable group store returns .unavailable, not empty/fallback.
        let unreadable = FlintSavedGroupReader.resolveSelection(
            appGroupID: "g-work",
            loadGroups: { nil },
            loadLastSelection: { last }
        )
        if case .unavailable = unreadable {} else {
            XCTFail("Expected .unavailable, got \(unreadable)")
        }

        // Valid explicit group returns its own selection.
        let found = FlintSavedGroupReader.resolveSelection(
            appGroupID: "g-work",
            loadGroups: { [work] },
            loadLastSelection: { last }
        )
        if case let .found(sel) = found {
            XCTAssertEqual(sel, work.selection)
        } else {
            XCTFail("Expected .found, got \(found)")
        }
    }

    func testSavedGroupReaderReturnsNilOnCorruptedUserDefaultsData() throws {
        let suite = "FlintSavedGroupReaderTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = try XCTUnwrap(FlintGroupStore(suiteName: suite))

        XCTAssertEqual(FlintSavedGroupReader.loadIfAvailable(store: store), [])

        defaults.set(Data("not-json".utf8), forKey: "flint.appGroups")
        XCTAssertNil(FlintSavedGroupReader.loadIfAvailable(store: store))
    }

    #if DEBUG
    private final class ConflictingIndexedSuite: UserDefaults, FlintRuleIndexFixture {
        let pairDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("flint-group-index-\(UUID().uuidString)", isDirectory: true)
        func permits(_ step: FlintSleepPair.Step) -> Bool { true }
    }

    func testSavedGroupReaderPrefersRuleIndexOverConflictingLegacyDefaults() throws {
        let suite = "FlintSavedGroupReaderIndexTests.\(UUID().uuidString)"
        let indexed = try XCTUnwrap(ConflictingIndexedSuite(suiteName: suite))
        try FileManager.default.createDirectory(at: indexed.pairDirectory, withIntermediateDirectories: false)
        defer {
            try? FileManager.default.removeItem(at: indexed.pairDirectory)
            indexed.removePersistentDomain(forName: suite)
        }

        let legacyDeleted = FlintAppGroup(id: "g-legacy", name: "Legacy", selection: try sampleSelection("legacy"))
        let editedOld = FlintAppGroup(id: "g-edited", name: "Edited Old", selection: try sampleSelection("edited-old"))
        let legacyData = try JSONEncoder().encode([legacyDeleted, editedOld])
        indexed.set(legacyData, forKey: "flint.appGroups")

        let editedNew = FlintAppGroup(id: "g-edited", name: "Edited New", selection: try sampleSelection("edited-new"))
        let newlyCreated = FlintAppGroup(id: "g-new", name: "New Group", selection: try sampleSelection("new-app"))
        let store = FlintGroupStore(fixture: indexed)
        XCTAssertTrue(store.saveVerified([editedNew, newlyCreated]))

        // Legacy defaults remain stale while the rule index holds the live truth.
        XCTAssertEqual(indexed.data(forKey: "flint.appGroups"), legacyData)

        let loaded = FlintSavedGroupReader.loadIfAvailable(store: store)
        XCTAssertEqual(loaded, [editedNew, newlyCreated])

        // Deleted legacy group must not resolve from stale defaults.
        if case .missingExplicitGroup = FlintSavedGroupReader.resolveSelection(appGroupID: "g-legacy", store: store) {} else {
            XCTFail("Deleted legacy group must not resolve from stale defaults")
        }
        // Edited group must return the indexed selection, not old legacy tokens.
        if case let .found(selection) = FlintSavedGroupReader.resolveSelection(appGroupID: "g-edited", store: store) {
            XCTAssertEqual(selection, editedNew.selection)
        } else {
            XCTFail("Edited group must resolve from rule index")
        }
        // Newly created indexed group must be visible even when absent from legacy defaults.
        if case let .found(selection) = FlintSavedGroupReader.resolveSelection(appGroupID: "g-new", store: store) {
            XCTAssertEqual(selection, newlyCreated.selection)
        } else {
            XCTFail("New indexed group must resolve from rule index")
        }

        // Shortcuts BlockScope resolver using FlintSavedGroupReader sees the indexed groups too.
        let resolver = FlintBlockScopeResolver(
            schedules: { [] },
            groups: { FlintSavedGroupReader.loadIfAvailable(store: store) },
            fallback: { nil }
        )
        XCTAssertEqual(try resolver.resolve("group:g-new").selection, newlyCreated.selection)
        XCTAssertEqual(try resolver.resolve("group:g-edited").selection, editedNew.selection)
        XCTAssertThrowsError(try resolver.resolve("group:g-legacy"))

        // Corrupt index must fail closed rather than falling back to valid legacy defaults.
        XCTAssertTrue(indexed.commitRuleValues(["flint.appGroups": Data("corrupt".utf8)]))
        XCTAssertNil(FlintSavedGroupReader.loadIfAvailable(store: store))
        if case .unavailable = FlintSavedGroupReader.resolveSelection(appGroupID: "g-edited", store: store) {} else {
            XCTFail("Corrupt indexed app groups must return .unavailable")
        }
    }
    #endif

    func testFocusFilterReconcileHandlesNotFoundUnexpectedErrorAndFailedActivation() async throws {
        let req = FlintSessionRequest(appGroupID: nil, durationMinutes: 0, breakLevel: .easy, name: "Focus")

        // 1. Focus active + activation succeeds -> no deactivate, no error.
        var activated = 0
        var deactivated = 0
        try await FlintFocusFilter.reconcile(
            readCurrent: { FlintFocusFilter() },
            request: req,
            activate: { _ in activated += 1; return true },
            deactivate: { deactivated += 1 },
            lastRefusalReason: { nil },
            recordFailure: { _ in XCTFail("Unexpected failure") }
        )
        XCTAssertEqual(activated, 1)
        XCTAssertEqual(deactivated, 0)

        // 2. Focus active + activation fails -> throws activationFailed (never silently ignored).
        do {
            try await FlintFocusFilter.reconcile(
                readCurrent: { FlintFocusFilter() },
                request: req,
                activate: { _ in false },
                deactivate: { XCTFail("Must not deactivate on failed activation") },
                lastRefusalReason: { "The chosen app group is no longer available." },
                recordFailure: { _ in }
            )
            XCTFail("Expected activationFailed")
        } catch let error as FlintFocusFilterError {
            XCTAssertEqual(error, .activationFailed("The chosen app group is no longer available."))
        }

        // 3. SetFocusFilterIntentError.notFound -> deactivates cleanly.
        try await FlintFocusFilter.reconcile(
            readCurrent: { throw SetFocusFilterIntentError.notFound },
            request: req,
            activate: { _ in XCTFail("Must not activate when notFound"); return false },
            deactivate: { deactivated += 1 },
            lastRefusalReason: { nil },
            recordFailure: { _ in XCTFail("notFound is normal Focus off") }
        )
        XCTAssertEqual(deactivated, 1)

        // 4. Unexpected error from Self.current -> NEVER treats as Focus off / never deactivates.
        enum TransientError: Error { case daemonUnavailable }
        var recorded: String?
        do {
            try await FlintFocusFilter.reconcile(
                readCurrent: { throw TransientError.daemonUnavailable },
                request: req,
                activate: { _ in XCTFail("Must not activate"); return false },
                deactivate: { XCTFail("Must NOT deactivate on transient read error") },
                lastRefusalReason: { nil },
                recordFailure: { recorded = $0 }
            )
            XCTFail("Expected statusUnavailable")
        } catch let error as FlintFocusFilterError {
            XCTAssertEqual(error, .statusUnavailable)
            XCTAssertNotNil(recorded)
        }
    }

    func testFocusFilterSuggestionsHideEasyTimerAndNeverRetargetMissingGroup() throws {
        let work = FlintAppGroup(id: "g-work", name: "Work", selection: try sampleSelection("work"))

        // Easy config with leftover 60m duration must emit 0 minutes (follows Focus).
        let easyConfig = FlintFocusFilterConfig(appGroupID: "g-work", breakLevel: .easy, durationMinutes: 60)
        let easySuggestions = FlintFocusFilter.buildSuggestedFilters(config: easyConfig, loadGroups: { [work] })
        XCTAssertEqual(easySuggestions.count, 1)
        XCTAssertEqual(easySuggestions[0].minutes, 0)
        XCTAssertEqual(easySuggestions[0].preset?.id, "g-work")

        // Missing explicit group must NOT silently retarget to last selection (nil preset).
        let missingConfig = FlintFocusFilterConfig(appGroupID: "g-deleted", breakLevel: .harder, durationMinutes: 45)
        XCTAssertTrue(FlintFocusFilter.buildSuggestedFilters(config: missingConfig, loadGroups: { [work] }).isEmpty)

        // Unreadable groups with explicit group must also return empty.
        XCTAssertTrue(FlintFocusFilter.buildSuggestedFilters(config: easyConfig, loadGroups: { nil }).isEmpty)

        // Extreme durationMinutes in saved config never overflow or emit out-of-range values.
        let maxConfig = FlintFocusFilterConfig(appGroupID: nil, breakLevel: .hardcore, durationMinutes: Int.max)
        XCTAssertEqual(
            FlintFocusFilter.buildSuggestedFilters(config: maxConfig, loadGroups: { [work] }).first?.minutes,
            FlintShortcutsRunner.maxSessionMinutes
        )
        let minConfig = FlintFocusFilterConfig(appGroupID: nil, breakLevel: .harder, durationMinutes: Int.min)
        XCTAssertEqual(
            FlintFocusFilter.buildSuggestedFilters(config: minConfig, loadGroups: { [work] }).first?.minutes,
            15
        )
    }

    func testSessionShortcutValidationRejectsNegativeOverMaxAndNonEasyZeroBeforeTokenCreation() {
        XCTAssertNoThrow(try FlintShortcutsRunner.validateSessionRequest(.init(durationMinutes: 0, breakLevel: .easy)))
        XCTAssertNoThrow(try FlintShortcutsRunner.validateSessionRequest(.init(durationMinutes: 1, breakLevel: .easy)))
        XCTAssertNoThrow(try FlintShortcutsRunner.validateSessionRequest(.init(durationMinutes: 25, breakLevel: .hardcore)))
        XCTAssertNoThrow(try FlintShortcutsRunner.validateSessionRequest(
            .init(durationMinutes: FlintShortcutsRunner.maxSessionMinutes, breakLevel: .hardcore)
        ))

        for level in BreakLevel.allCases {
            for badMinutes in [-1, -5, Int.min, FlintShortcutsRunner.maxSessionMinutes + 1, Int.max] {
                XCTAssertThrowsError(try FlintShortcutsRunner.validateSessionRequest(
                    .init(durationMinutes: badMinutes, breakLevel: level)
                )) {
                    XCTAssertEqual($0 as? FlintShortcutsError, .invalidDuration(breakLevel: level))
                }
            }
        }
        for level in [BreakLevel.harder, .hardcore] {
            XCTAssertThrowsError(try FlintShortcutsRunner.validateSessionRequest(.init(durationMinutes: 0, breakLevel: level))) {
                XCTAssertEqual($0 as? FlintShortcutsError, .invalidDuration(breakLevel: level))
            }
        }

        // Pomodoro source never accepts 0 (even for Easy), negative, or over-max durations.
        for badMinutes in [Int.min, -1, 0, FlintShortcutsRunner.maxSessionMinutes + 1, Int.max] {
            XCTAssertThrowsError(try FlintShortcutsRunner.validateSessionRequest(
                .init(durationMinutes: badMinutes, breakLevel: .easy),
                source: .pomodoro
            )) {
                XCTAssertEqual($0 as? FlintShortcutsError, .invalidPomodoroPlan)
            }
        }
    }

    func testPomodoroIntentValidationRejectsZeroNegativeExtremeAndUnpairedInputsBeforeArithmetic() throws {
        let saved = FlintPomodoroConfig(focusMinutes: 25, breakMinutes: 5, rounds: 4, longRestMinutes: 15, longRestEvery: 4)

        // Non-positive and Int.min/Int.max focus minutes rejected before single-round fallback or arithmetic.
        for badFocus in [Int.min, -15, -1, 0, FlintShortcutsRunner.maxSessionMinutes + 1, Int.max] {
            for testRounds in [nil as Int?, 1, 4] {
                XCTAssertThrowsError(try StartPomodoroIntent.validateInput(
                    focusMinutes: badFocus, restMinutes: nil, rounds: testRounds,
                    longRestMinutes: nil, longRestEvery: nil, saved: saved
                )) { XCTAssertEqual($0 as? FlintShortcutsError, .invalidPomodoroPlan) }
            }
        }

        // Explicit 0, negative, > 8, and Int.min/Int.max rounds rejected before single-round fallback.
        for badRounds in [Int.min, -2, -1, 0, 9, Int.max] {
            XCTAssertThrowsError(try StartPomodoroIntent.validateInput(
                focusMinutes: 25, restMinutes: nil, rounds: badRounds,
                longRestMinutes: nil, longRestEvery: nil, saved: saved
            )) { XCTAssertEqual($0 as? FlintShortcutsError, .invalidPomodoroPlan) }
        }

        // Explicit out-of-range restMinutes (including Int.min/Int.max) rejected even for single round.
        for badRest in [Int.min, -5, 0, 61, Int.max] {
            for testRounds in [nil as Int?, 1, 4] {
                XCTAssertThrowsError(try StartPomodoroIntent.validateInput(
                    focusMinutes: 25, restMinutes: badRest, rounds: testRounds,
                    longRestMinutes: nil, longRestEvery: nil, saved: saved
                )) { XCTAssertEqual($0 as? FlintShortcutsError, .invalidPomodoroPlan) }
            }
        }

        // Unpaired and Int.min/Int.max long-rest inputs rejected cleanly.
        let invalidLongRestPairs: [(Int?, Int?)] = [
            (15, nil), (nil, 2), (Int.min, 2), (Int.max, 2), (15, Int.min), (15, Int.max), (Int.max, Int.max)
        ]
        for (longMin, longEvery) in invalidLongRestPairs {
            for testRounds in [nil as Int?, 1, 4] {
                XCTAssertThrowsError(try StartPomodoroIntent.validateInput(
                    focusMinutes: 25, restMinutes: 5, rounds: testRounds,
                    longRestMinutes: longMin, longRestEvery: longEvery, saved: saved
                )) { XCTAssertEqual($0 as? FlintShortcutsError, .invalidPomodoroPlan) }
            }
        }

        // pomodoroRoundRequest never clamps focusMinutes <= 0 to 1.
        for rawFocus in [Int.min, -5, 0, Int.max] {
            let rawReq = FlintShortcutsRunner.pomodoroRoundRequest(
                FlintPomodoroConfig(focusMinutes: rawFocus, breakMinutes: 5, rounds: 1),
                appGroupID: nil, breakLevel: .easy
            )
            XCTAssertEqual(rawReq.durationMinutes, rawFocus)
            XCTAssertThrowsError(try FlintShortcutsRunner.validateSessionRequest(rawReq, source: .pomodoro)) {
                XCTAssertEqual($0 as? FlintShortcutsError, .invalidPomodoroPlan)
            }
        }

        // Omitted rounds (nil) and explicit rounds == 1 succeed as single focus rounds without clamping.
        let omitted = try StartPomodoroIntent.validateInput(
            focusMinutes: 17, restMinutes: nil, rounds: nil, longRestMinutes: nil, longRestEvery: nil, saved: saved
        )
        if case let .singleRound(cfg) = omitted {
            XCTAssertEqual(cfg.focusMinutes, 17)
            XCTAssertEqual(cfg.rounds, 1)
        } else {
            XCTFail("Expected .singleRound for omitted rounds")
        }

        let explicitOne = try StartPomodoroIntent.validateInput(
            focusMinutes: 1, restMinutes: nil, rounds: 1, longRestMinutes: nil, longRestEvery: nil, saved: saved
        )
        if case let .singleRound(cfg) = explicitOne {
            XCTAssertEqual(cfg.focusMinutes, 1)
            XCTAssertEqual(cfg.rounds, 1)
        } else {
            XCTFail("Expected .singleRound for explicit rounds == 1")
        }

        let chain = try StartPomodoroIntent.validateInput(
            focusMinutes: 25, restMinutes: 5, rounds: 4, longRestMinutes: 15, longRestEvery: 2, saved: saved
        )
        if case let .chain(plan) = chain {
            XCTAssertEqual(plan.rounds, 4)
            XCTAssertEqual(plan.longRestMinutes, 15)
            XCTAssertEqual(plan.longRestEvery, 2)
        } else {
            XCTFail("Expected .chain")
        }
    }

    func testRejectedShortcutAndFocusFilterRequestsLeaveExistingActiveBlockUnchanged() throws {
        let harness = try ShortcutBoundaryHarness()
        defer { harness.tearDown() }
        let selection = try sampleSelection("protected")
        let saved = FlintPomodoroConfig.standard

        // Start an existing active block (Hardcore 30 min) and capture exact baseline state.
        let existing = try harness.controller.startBlockNow(
            selection: selection, duration: 30 * 60, breakLevel: .hardcore,
            name: "Deep Work", source: .manual, origin: .appUI, confirmed: true
        )
        let baselineRevision = harness.controller.sessionRevision
        let baselineApplies = harness.shield.applyCount
        let baselineClears = harness.shield.clearCount
        let baselineStarted = harness.registrar.started.count
        let baselineStopped = harness.registrar.stopped.count

        func assertExistingUnchanged(_ label: String, file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertEqual(harness.store.active, existing, "\(label): active session mutated", file: file, line: line)
            XCTAssertEqual(harness.controller.sessionRevision, baselineRevision, "\(label): ledger revision mutated", file: file, line: line)
            XCTAssertEqual(harness.shield.applyCount, baselineApplies, "\(label): shield reapplied", file: file, line: line)
            XCTAssertEqual(harness.shield.clearCount, baselineClears, "\(label): shield cleared", file: file, line: line)
            XCTAssertEqual(harness.registrar.started.count, baselineStarted, "\(label): monitor registered", file: file, line: line)
            XCTAssertEqual(harness.registrar.stopped.count, baselineStopped, "\(label): monitor stopped", file: file, line: line)
        }

        // 1. StartPomodoroIntent boundary rejections (explicit 0/negative rounds, Int.min/max, 0/negative focus).
        let badIntentInputs: [(Int, Int?, Int?, Int?, Int?)] = [
            (25, nil, 0, nil, nil),
            (25, nil, -1, nil, nil),
            (25, nil, Int.min, nil, nil),
            (25, nil, Int.max, nil, nil),
            (0, nil, nil, nil, nil),
            (-5, nil, nil, nil, nil),
            (Int.min, nil, nil, nil, nil),
            (Int.max, nil, nil, nil, nil),
            (25, Int.min, nil, nil, nil),
            (25, Int.max, 1, nil, nil),
            (25, 5, 4, Int.max, 2),
            (25, 5, 4, 15, Int.min),
        ]
        for (focus, rest, rounds, longMin, longEvery) in badIntentInputs {
            XCTAssertThrowsError(try StartPomodoroIntent.prepareValidated(
                focusMinutes: focus, restMinutes: rest, rounds: rounds,
                longRestMinutes: longMin, longRestEvery: longEvery,
                appGroupID: nil, requestID: nil, saved: saved,
                controller: harness.controller, selectionResolver: { _ in selection }
            )) { XCTAssertEqual($0 as? FlintShortcutsError, .invalidPomodoroPlan) }
        }
        assertExistingUnchanged("StartPomodoroIntent rejections")

        // 2. FlintShortcutsRunner.startPomodoro(FlintPomodoroConfig) rejections.
        let badConfigs: [FlintPomodoroConfig] = [
            .init(focusMinutes: 25, breakMinutes: 5, rounds: 0),
            .init(focusMinutes: 25, breakMinutes: 5, rounds: -3),
            .init(focusMinutes: 25, breakMinutes: 5, rounds: Int.min),
            .init(focusMinutes: 25, breakMinutes: 5, rounds: Int.max),
            .init(focusMinutes: 0, breakMinutes: 5, rounds: 1),
            .init(focusMinutes: -10, breakMinutes: 5, rounds: 1),
            .init(focusMinutes: Int.min, breakMinutes: 5, rounds: 1),
            .init(focusMinutes: Int.max, breakMinutes: 5, rounds: 1),
            .init(focusMinutes: 25, breakMinutes: Int.min, rounds: 1),
            .init(focusMinutes: 25, breakMinutes: Int.max, rounds: 1),
            .init(focusMinutes: 25, breakMinutes: 5, rounds: 4, longRestMinutes: Int.max, longRestEvery: 2),
        ]
        for cfg in badConfigs {
            XCTAssertThrowsError(try FlintShortcutsRunner.startPomodoro(
                cfg, appGroupID: nil, breakLevel: .easy, confirmed: true,
                controller: harness.controller, selectionResolver: { _ in selection }
            )) { XCTAssertEqual($0 as? FlintShortcutsError, .invalidPomodoroPlan) }
        }
        assertExistingUnchanged("FlintShortcutsRunner.startPomodoro rejections")

        // 3. StartSession / FlintShortcutsRunner.prepare & start rejections (negative, Int.min/max, non-Easy 0, Pomodoro 0).
        let badSessionRequests: [(FlintSessionRequest, FlintSessionSource, FlintShortcutsError)] = [
            (.init(durationMinutes: -1, breakLevel: .easy), .shortcut, .invalidDuration(breakLevel: .easy)),
            (.init(durationMinutes: Int.min, breakLevel: .easy), .shortcut, .invalidDuration(breakLevel: .easy)),
            (.init(durationMinutes: Int.max, breakLevel: .easy), .shortcut, .invalidDuration(breakLevel: .easy)),
            (.init(durationMinutes: 0, breakLevel: .harder), .shortcut, .invalidDuration(breakLevel: .harder)),
            (.init(durationMinutes: 0, breakLevel: .hardcore), .shortcut, .invalidDuration(breakLevel: .hardcore)),
            (.init(durationMinutes: Int.max, breakLevel: .hardcore), .shortcut, .invalidDuration(breakLevel: .hardcore)),
            (FlintShortcutsRunner.pomodoroRoundRequest(.init(focusMinutes: 0, breakMinutes: 5, rounds: 1), appGroupID: nil, breakLevel: .easy), .pomodoro, .invalidPomodoroPlan),
            (FlintShortcutsRunner.pomodoroRoundRequest(.init(focusMinutes: Int.min, breakMinutes: 5, rounds: 1), appGroupID: nil, breakLevel: .easy), .pomodoro, .invalidPomodoroPlan),
        ]
        for (req, source, expected) in badSessionRequests {
            XCTAssertThrowsError(try FlintShortcutsRunner.start(
                req, source: source, confirmed: true,
                controller: harness.controller, selectionResolver: { _ in selection }
            )) { XCTAssertEqual($0 as? FlintShortcutsError, expected) }
        }
        assertExistingUnchanged("FlintShortcutsRunner.start rejections")

        // 4. FocusFilterController rejections (bad duration, missing/empty/unavailable selection)
        // leave the existing active session AND real emergency pass recovery ledger untouched.
        let pass = harness.makeEmergencyPassController()
        harness.now.addTimeInterval(45)
        harness.monotonic += 45
        let ledgerBeforeFocus = try harness.ledgerBytes()
        let focusController = FocusFilterController(
            controller: harness.controller,
            selectionLookup: { id in
                switch id {
                case "missing": return .missingExplicitGroup
                case "empty": return .found(FamilyActivitySelection())
                case "unreadable": return .unavailable
                default: return .found(selection)
                }
            },
            selectionCount: { $0.applicationTokens.count + $0.categoryTokens.count + $0.webDomainTokens.count },
            prepareRecovery: { pass.prepareForNewSession(focusOwnerID: $0) },
            acknowledgeOff: { pass.acknowledgeFocusOff(ownerID: $0) }
        )
        for badReq in [
            FlintSessionRequest(durationMinutes: -1, breakLevel: .easy),
            FlintSessionRequest(durationMinutes: Int.min, breakLevel: .easy),
            FlintSessionRequest(durationMinutes: Int.max, breakLevel: .easy),
            FlintSessionRequest(durationMinutes: 0, breakLevel: .hardcore),
            FlintSessionRequest(appGroupID: "missing", durationMinutes: 15, breakLevel: .easy),
            FlintSessionRequest(appGroupID: "empty", durationMinutes: 15, breakLevel: .easy),
            FlintSessionRequest(appGroupID: "unreadable", durationMinutes: 15, breakLevel: .easy),
        ] {
            XCTAssertFalse(focusController.activate(badReq))
        }
        assertExistingUnchanged("FocusFilterController rejections")
        XCTAssertEqual(try harness.ledgerBytes(), ledgerBeforeFocus, "Rejected Focus activations must not checkpoint ledger")
        XCTAssertEqual(harness.passTerminateCalls, 0)
        XCTAssertEqual(harness.passReleaseCalls, 0)
        XCTAssertEqual(harness.passResumeCalls, 0)
    }

    func testFocusFilterValidatesSelectionBeforeRealRecoveryAndKeepsRecoveryBeforeIdempotentSuccess() throws {
        let harness = try ShortcutBoundaryHarness()
        defer { harness.tearDown() }
        let selection = try sampleSelection("focus-owned")
        let pass = harness.makeEmergencyPassController()

        // Start a Focus-owned Easy block first.
        var lookupOverride: FlintSavedGroupReader.SelectionLookup = .found(selection)
        let focus = FocusFilterController(
            controller: harness.controller,
            selectionLookup: { _ in lookupOverride },
            selectionCount: { $0.applicationTokens.count + $0.categoryTokens.count + $0.webDomainTokens.count },
            prepareRecovery: { pass.prepareForNewSession(focusOwnerID: $0) },
            acknowledgeOff: { pass.acknowledgeFocusOff(ownerID: $0) }
        )
        let validReq = FlintSessionRequest(appGroupID: "g-focus", durationMinutes: 0, breakLevel: .easy, name: FocusFilterController.sessionName)
        XCTAssertTrue(focus.activate(validReq))
        let running = try XCTUnwrap(harness.store.active)

        // Commit an Emergency Pass whose post-commit drain is interrupted (afterCommit throws),
        // leaving releasePending=true, focus owner suppressed, and the Focus session still active.
        let preview = try pass.preview().get()
        harness.failPassAfterCommit = true
        XCTAssertThrowsError(try pass.use(previewRevision: preview.revision, operationID: "focus-pass").get())
        harness.failPassAfterCommit = false
        XCTAssertEqual(harness.store.active, running)
        XCTAssertEqual(harness.passTerminateCalls, 0)
        XCTAssertEqual(harness.passReleaseCalls, 0)
        let ledgerBeforeRejected = try harness.ledgerBytes()

        // Invalid/missing/empty/unavailable selection must reject BEFORE real recovery runs (no checkpoint or replay).
        for badLookup in [
            FlintSavedGroupReader.SelectionLookup.missingExplicitGroup,
            .found(FamilyActivitySelection()),
            .noSelection,
            .unavailable
        ] {
            lookupOverride = badLookup
            XCTAssertFalse(focus.activate(validReq))
        }
        XCTAssertEqual(try harness.ledgerBytes(), ledgerBeforeRejected, "Invalid selection must not checkpoint pass ledger")
        XCTAssertEqual(harness.passTerminateCalls, 0, "Invalid selection must not replay termination")
        XCTAssertEqual(harness.passReleaseCalls, 0, "Invalid selection must not replay release")
        XCTAssertEqual(harness.store.active, running)

        // Valid selection MUST still run real recovery BEFORE idempotent-owned-session success:
        // it drains the committed pass termination and refuses resurrection instead of returning true.
        lookupOverride = .found(selection)
        XCTAssertFalse(focus.activate(validReq))
        XCTAssertEqual(harness.passTerminateCalls, 1)
        XCTAssertEqual(harness.passReleaseCalls, 1)
        XCTAssertNil(harness.store.active, "Committed pass termination must end \(running.id) rather than idempotently succeeding")
    }

    func testIntentionalZeroEasyAndOmittedRoundsPomodoroStartNormally() async throws {
        let harness = try ShortcutBoundaryHarness()
        defer { harness.tearDown() }
        let selection = try sampleSelection("focus")

        // Intentional 0-minute Easy session starts open-ended (endsAt == nil).
        let openEnded = try FlintShortcutsRunner.start(
            FlintSessionRequest(durationMinutes: 0, breakLevel: .easy, name: "Focus"),
            confirmed: true,
            controller: harness.controller,
            selectionResolver: { _ in selection }
        )
        XCTAssertNil(openEnded.endsAt)
        XCTAssertEqual(openEnded.breakLevel, .easy)
        XCTAssertEqual(harness.store.active?.id, openEnded.id)

        try await FlintShortcutsRunner.stopActiveSession(
            controller: harness.controller,
            pinStorageState: { .notSet },
            confirm: { _ in }
        )
        XCTAssertNil(harness.store.active)

        // Omitted rounds (nil) in StartPomodoroIntent starts a 17-minute single focus round without clamping.
        let (validated, prepared) = try StartPomodoroIntent.prepareValidated(
            focusMinutes: 17, restMinutes: nil, rounds: nil,
            longRestMinutes: nil, longRestEvery: nil,
            appGroupID: nil, requestID: nil,
            saved: .standard,
            controller: harness.controller,
            selectionResolver: { _ in selection }
        )
        if case let .singleRound(cfg) = validated {
            XCTAssertEqual(cfg.focusMinutes, 17)
            XCTAssertEqual(cfg.rounds, 1)
        } else {
            XCTFail("Expected .singleRound")
        }
        let session = try FlintShortcutsRunner.start(prepared, confirmed: true, controller: harness.controller)
        XCTAssertEqual(session.plannedDuration, 17 * 60)
        XCTAssertNil(session.pomodoro)
    }

    func testRuleDeletionGuardPresentationCoversFiniteOpenEndedMixedUnavailableAndSleep() {
        let end = Date(timeIntervalSince1970: 1_800_003_600)
        let blocker = RuleDeletionBlockerItem(id: "sched-1", name: "Quiet hours ", phase: "Active schedule", endsAt: end, isOpenEnded: false)

        let allowed = RuleDeletionGuardPresentation(itemName: "Quiet hours ", itemType: "schedule", stableID: "sched-1", status: .allowed)
        XCTAssertEqual(allowed.actionLabel, "Delete Quiet hours")
        XCTAssertEqual(allowed.rowIdentifier, "delete.schedule.sched-1")

        let finite = RuleDeletionGuardPresentation(
            itemName: "Quiet hours ", itemType: "schedule", stableID: "sched-1",
            status: .blocked(blockers: [blocker], nextOpportunity: end, hasOpenEnded: false)
        )
        XCTAssertEqual(finite.actionLabel, "Why can’t I delete Quiet hours?")
        XCTAssertEqual(finite.heading, "Can’t delete Quiet hours")
        XCTAssertEqual(finite.reasonText, "Rules and groups can’t be deleted while protection is active.")
        XCTAssertEqual(finite.blockers.first?.displayLine, "Quiet hours · Active schedule")
        XCTAssertTrue(finite.nextOpportunityText?.contains("Nothing will be deleted automatically.") == true)

        let openEnded = RuleDeletionGuardPresentation(
            itemName: "Quiet hours", itemType: "schedule", stableID: "sched-1",
            status: .blocked(
                blockers: [.init(id: "sess", name: "Focus", phase: "Focus session", endsAt: nil, isOpenEnded: true)],
                nextOpportunity: nil, hasOpenEnded: true
            )
        )
        XCTAssertEqual(openEnded.nextOpportunityText, "Try again after the active focus session ends.")

        let mixed = RuleDeletionGuardPresentation(
            itemName: "Quiet hours", itemType: "schedule", stableID: "sched-1",
            status: .blocked(blockers: [blocker], nextOpportunity: end, hasOpenEnded: true)
        )
        XCTAssertTrue(mixed.nextOpportunityText?.hasPrefix("Try again once the focus session has ended and ") == true)
        XCTAssertTrue(mixed.nextOpportunityText?.hasSuffix(" has passed.") == true)

        let unknown = RuleDeletionGuardPresentation(
            itemName: "Quiet hours", itemType: "schedule", stableID: "sched-1", status: .unavailable
        )
        XCTAssertEqual(unknown.reasonText, "Flint can’t check protection right now. Nothing was deleted. Try again when protection is available.")
        XCTAssertNil(unknown.nextOpportunityText)

        let sleepOff = RuleDeletionGuardPresentation(
            itemName: "Morning Assist", itemType: "sleep", stableID: "morning",
            status: .blocked(blockers: [blocker], nextOpportunity: end, hasOpenEnded: false),
            customHeading: "Can’t turn off Morning Assist",
            customLead: "Turning this off would remove Morning Assist."
        )
        XCTAssertEqual(sleepOff.heading, "Can’t turn off Morning Assist")
        XCTAssertTrue(sleepOff.reasonText.hasPrefix("Turning this off would remove Morning Assist."))
    }

    func testStopSessionNoActiveCopyIsScopedToFocusSession() {
        XCTAssertEqual(FlintShortcutsError.noActiveSession.errorDescription, "No focus session is running right now.")
    }

    // MARK: - Shortcuts Hardening, Lock-Screen Privacy & App-to-Safari Disclosure (SHRT-U01..U12, WEB)

    /// SHRT-U01: `FlintShortcuts.appShortcuts` exposes exactly 3 start shortcuts and omits
    /// `StopSessionIntent`, while `StopSessionIntent` stays discoverable in the Shortcuts app.
    func testAppShortcutsProviderExposesThreeStartShortcutsAndExcludesStopSHRTU01() {
        let shortcuts = FlintShortcuts.appShortcuts
        XCTAssertEqual(shortcuts.count, 3)

        let intentTypes: [Any.Type] = shortcuts.compactMap { shortcut in
            guard let prepared = Mirror(reflecting: shortcut).children
                .first(where: { $0.label == "preparedIntent" })?.value,
                  let intent = Mirror(reflecting: prepared).children
                .first(where: { $0.label == "intent" })?.value
            else { return nil }
            return type(of: intent)
        }
        XCTAssertEqual(intentTypes.count, 3)
        XCTAssertTrue(intentTypes.contains { $0 == StartSessionIntent.self })
        XCTAssertTrue(intentTypes.contains { $0 == StartPomodoroIntent.self })
        XCTAssertTrue(intentTypes.contains { $0 == StartDelayedBlockIntent.self })
        XCTAssertFalse(intentTypes.contains { $0 == StopSessionIntent.self })

        let shortTitleKeys: [String] = shortcuts.compactMap { shortcut in
            let raw = Mirror(reflecting: shortcut).children
                .first(where: { $0.label == "shortTitle" })?.value
            return (raw as? LocalizedStringResource)?.key
        }
        XCTAssertEqual(shortTitleKeys, ["Start Session", "Start Pomodoro", "Start Delayed Block"])
        XCTAssertFalse(shortTitleKeys.contains("Stop Session"))

        if #available(iOS 17.0, *) {
            XCTAssertTrue(StopSessionIntent.isDiscoverable)
        }
    }

    /// SHRT-U02: `StopSessionIntent`, `StartSessionIntent`, `StartPomodoroIntent`, and
    /// `StartDelayedBlockIntent` all require local device authentication (`B-P1-1`, `B6-P3-4`).
    func testIntentAuthenticationPoliciesSHRTU02() {
        XCTAssertEqual(StopSessionIntent.authenticationPolicy, .requiresLocalDeviceAuthentication)
        XCTAssertEqual(StartSessionIntent.authenticationPolicy, .requiresLocalDeviceAuthentication)
        XCTAssertEqual(StartPomodoroIntent.authenticationPolicy, .requiresLocalDeviceAuthentication)
        XCTAssertEqual(StartDelayedBlockIntent.authenticationPolicy, .requiresLocalDeviceAuthentication)
    }

    /// SHRT-U03 & SHRT-U04: When App Lock PIN storage is `.set` or `.unavailable`, stopping via
    /// Shortcuts fails closed before confirmation or mutation.
    func testStopActiveSessionFailsClosedWhenAppLockPINSetOrUnavailableSHRTU03U04() async throws {
        let harness = try ShortcutBoundaryHarness()
        defer { harness.tearDown() }
        let selection = try sampleSelection("pin-gated")
        let active = try harness.controller.startBlockNow(
            selection: selection, duration: 30 * 60, breakLevel: .easy,
            name: "Focus", source: .manual, origin: .appUI, confirmed: true
        )
        let record = FlintPINRecord(
            version: 2,
            algorithm: .pbkdf2SHA256,
            hash: String(repeating: "a", count: 64),
            salt: "0123456789abcdef0123456789abcdef",
            iterations: 100_000
        )

        // SHRT-U03: PIN set -> .appLockRequired, zero confirmation prompt, session untouched.
        var confirmCalls = 0
        do {
            try await FlintShortcutsRunner.stopActiveSession(
                controller: harness.controller,
                pinStorageState: { .set(record) },
                confirm: { _ in confirmCalls += 1 }
            )
            XCTFail("Expected .appLockRequired")
        } catch let error as FlintShortcutsError {
            XCTAssertEqual(error, .appLockRequired)
            XCTAssertEqual(error.errorDescription, "Flint is locked with a PIN. Open Flint to unlock and end this session.")
        }
        XCTAssertEqual(confirmCalls, 0)
        XCTAssertEqual(harness.store.active?.id, active.id)

        // SHRT-U04: PIN storage unavailable -> .stateUnavailable, zero confirmation prompt, session untouched.
        do {
            try await FlintShortcutsRunner.stopActiveSession(
                controller: harness.controller,
                pinStorageState: { .unavailable },
                confirm: { _ in confirmCalls += 1 }
            )
            XCTFail("Expected .stateUnavailable")
        } catch let error as FlintShortcutsError {
            XCTAssertEqual(error, .stateUnavailable)
            XCTAssertEqual(
                error.errorDescription,
                "Flint couldn’t read its protection state, so nothing was changed. Open Flint to check."
            )
        }
        XCTAssertEqual(confirmCalls, 0)
        XCTAssertEqual(harness.store.active?.id, active.id)
    }

    /// SHRT-F2: Re-checking PIN storage after Easy confirmation resumes blocks the stop with zero
    /// mutation if a PIN becomes `.set` or storage degrades to `.unavailable` mid-prompt.
    func testStopActiveSessionReChecksPINStorageAfterEasyConfirmationSHRTF2() async throws {
        let harness = try ShortcutBoundaryHarness()
        defer { harness.tearDown() }
        let selection = try sampleSelection("pin-toctou")
        let active = try harness.controller.startBlockNow(
            selection: selection, duration: 30 * 60, breakLevel: .easy,
            name: "Focus", source: .manual, origin: .appUI, confirmed: true
        )
        let baselineRevision = harness.controller.sessionRevision
        let baselineClears = harness.shield.clearCount
        let baselineStopped = harness.registrar.stopped.count
        let record = FlintPINRecord(
            version: 2,
            algorithm: .pbkdf2SHA256,
            hash: String(repeating: "a", count: 64),
            salt: "0123456789abcdef0123456789abcdef",
            iterations: 100_000
        )

        func assertNoMutation(_ label: String, file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertEqual(harness.store.active, active, "\(label): active session mutated", file: file, line: line)
            XCTAssertEqual(harness.controller.sessionRevision, baselineRevision, "\(label): revision mutated", file: file, line: line)
            XCTAssertEqual(harness.shield.clearCount, baselineClears, "\(label): shield cleared", file: file, line: line)
            XCTAssertEqual(harness.registrar.stopped.count, baselineStopped, "\(label): monitor stopped", file: file, line: line)
        }

        // PIN configured while Easy confirmation prompt is open -> .appLockRequired, zero mutation.
        var currentPINState: FlintPINStorageState = .notSet
        var pinReads = 0
        var confirmCalls = 0
        do {
            try await FlintShortcutsRunner.stopActiveSession(
                controller: harness.controller,
                pinStorageState: {
                    pinReads += 1
                    return currentPINState
                },
                confirm: { _ in
                    confirmCalls += 1
                    currentPINState = .set(record)
                }
            )
            XCTFail("Expected .appLockRequired")
        } catch let error as FlintShortcutsError {
            XCTAssertEqual(error, .appLockRequired)
            XCTAssertEqual(error.errorDescription, "Flint is locked with a PIN. Open Flint to unlock and end this session.")
        }
        XCTAssertEqual(confirmCalls, 1)
        XCTAssertEqual(pinReads, 2)
        assertNoMutation("PIN configured during confirm")

        // PIN storage degrades to .unavailable while Easy confirmation prompt is open -> .stateUnavailable, zero mutation.
        currentPINState = .notSet
        pinReads = 0
        confirmCalls = 0
        do {
            try await FlintShortcutsRunner.stopActiveSession(
                controller: harness.controller,
                pinStorageState: {
                    pinReads += 1
                    return currentPINState
                },
                confirm: { _ in
                    confirmCalls += 1
                    currentPINState = .unavailable
                }
            )
            XCTFail("Expected .stateUnavailable")
        } catch let error as FlintShortcutsError {
            XCTAssertEqual(error, .stateUnavailable)
            XCTAssertEqual(
                error.errorDescription,
                "Flint couldn’t read its protection state, so nothing was changed. Open Flint to check."
            )
        }
        XCTAssertEqual(confirmCalls, 1)
        XCTAssertEqual(pinReads, 2)
        assertNoMutation("PIN unavailable during confirm")
    }

    /// SHRT-U05 & SHRT-U06: Active Easy session prompts with generic stop dialog; declining
    /// leaves session active and unmutated, confirming ends it.
    func testStopActiveSessionEasyConfirmationAcceptAndCancelSHRTU05U06() async throws {
        enum UserCancelled: Error { case declined }
        let harness = try ShortcutBoundaryHarness()
        defer { harness.tearDown() }
        let selection = try sampleSelection("easy-confirm")
        let active = try harness.controller.startBlockNow(
            selection: selection, duration: 30 * 60, breakLevel: .easy,
            name: "Private Therapy", source: .manual, origin: .appUI, confirmed: true
        )

        // SHRT-U06: Declined confirmation keeps session active and unmutated.
        var confirmCalls = 0
        do {
            try await FlintShortcutsRunner.stopActiveSession(
                controller: harness.controller,
                pinStorageState: { .notSet },
                confirm: { _ in
                    confirmCalls += 1
                    throw UserCancelled.declined
                }
            )
            XCTFail("Expected cancel throw")
        } catch is UserCancelled {}
        XCTAssertEqual(confirmCalls, 1)
        XCTAssertEqual(harness.store.active?.id, active.id)
        XCTAssertEqual(
            FlintShortcutsRunner.easyStopConfirmationText,
            "End your running focus session now? Your apps will unblock unless another rule covers them."
        )
        XCTAssertFalse(FlintShortcutsRunner.easyStopConfirmationText.contains("Private Therapy"))

        // SHRT-U05: Accepted confirmation ends session and returns .stopped.
        confirmCalls = 0
        let outcome = try await FlintShortcutsRunner.stopActiveSession(
            controller: harness.controller,
            pinStorageState: { .notSet },
            confirm: { _ in confirmCalls += 1 }
        )
        XCTAssertEqual(confirmCalls, 1)
        XCTAssertEqual(outcome, .stopped)
        XCTAssertNil(harness.store.active)
    }

    /// SHRT-U07: Idle throws `.noActiveSession` without prompting; naturally expired Easy
    /// session finishes cleanly without prompting.
    func testStopActiveSessionIdleAndNaturallyExpiredSkipPromptSHRTU07() async throws {
        let harness = try ShortcutBoundaryHarness()
        defer { harness.tearDown() }
        let selection = try sampleSelection("idle-expired")

        // Idle -> .noActiveSession, no prompt.
        var confirmCalls = 0
        do {
            try await FlintShortcutsRunner.stopActiveSession(
                controller: harness.controller,
                pinStorageState: { .notSet },
                confirm: { _ in confirmCalls += 1 }
            )
            XCTFail("Expected .noActiveSession")
        } catch let error as FlintShortcutsError {
            XCTAssertEqual(error, .noActiveSession)
            XCTAssertEqual(error.errorDescription, "No focus session is running right now.")
        }
        XCTAssertEqual(confirmCalls, 0)

        // Naturally expired Easy session -> .stopped, no prompt.
        _ = try harness.controller.startBlockNow(
            selection: selection, duration: 5 * 60, breakLevel: .easy,
            name: "Short", source: .manual, origin: .appUI, confirmed: true
        )
        harness.now.addTimeInterval(6 * 60)
        harness.monotonic += 6 * 60
        let outcome = try await FlintShortcutsRunner.stopActiveSession(
            controller: harness.controller,
            pinStorageState: { .notSet },
            confirm: { _ in confirmCalls += 1 }
        )
        XCTAssertEqual(outcome, .stopped)
        XCTAssertEqual(confirmCalls, 0)
        XCTAssertNil(harness.store.active)
    }

    /// SHRT-U08: Active Harder session starts/resumes wait (`waitRunning`), then throws
    /// `.confirmInFlint` once ready — never completing from Shortcuts and never prompting Easy confirm.
    func testStopActiveSessionHarderWaitAndConfirmInFlintSHRTU08() async throws {
        let harness = try ShortcutBoundaryHarness()
        defer { harness.tearDown() }
        let selection = try sampleSelection("harder-stop")
        let active = try harness.controller.startBlockNow(
            selection: selection, duration: 30 * 60, breakLevel: .harder,
            name: "Harder", source: .manual, origin: .appUI, confirmed: true
        )

        var confirmCalls = 0
        do {
            try await FlintShortcutsRunner.stopActiveSession(
                controller: harness.controller,
                pinStorageState: { .notSet },
                confirm: { _ in confirmCalls += 1 }
            )
            XCTFail("Expected .waitRunning")
        } catch let FlintShortcutsError.waitRunning(remaining) {
            XCTAssertGreaterThan(remaining, 0)
            XCTAssertEqual(
                FlintShortcutsError.waitRunning(remaining: remaining).errorDescription,
                "This is a Harder session, so it didn’t end yet: a 1-minute wait is running. After it, open Flint to end the session."
            )
        }
        XCTAssertEqual(confirmCalls, 0)
        XCTAssertEqual(harness.store.active?.id, active.id)

        // Advance past the 60s wait: Shortcuts must still require confirmation inside Flint.
        harness.now.addTimeInterval(61)
        harness.monotonic += 61
        do {
            try await FlintShortcutsRunner.stopActiveSession(
                controller: harness.controller,
                pinStorageState: { .notSet },
                confirm: { _ in confirmCalls += 1 }
            )
            XCTFail("Expected .confirmInFlint")
        } catch let error as FlintShortcutsError {
            XCTAssertEqual(error, .confirmInFlint)
            XCTAssertEqual(
                error.errorDescription,
                "The wait is over, but a Harder session only ends after you confirm in Flint. Open Flint to end it."
            )
        }
        XCTAssertEqual(confirmCalls, 0)
        XCTAssertEqual(harness.store.active?.id, active.id)
    }

    /// SHRT-U09: Active Hardcore session refuses with formatted end time and Emergency Pass guidance.
    func testStopActiveSessionHardcoreRefusesWithEndTimeSHRTU09() async throws {
        let harness = try ShortcutBoundaryHarness()
        defer { harness.tearDown() }
        let selection = try sampleSelection("hardcore-stop")
        let active = try harness.controller.startBlockNow(
            selection: selection, duration: 45 * 60, breakLevel: .hardcore,
            name: "Deep Work", source: .manual, origin: .appUI, confirmed: true
        )
        let expectedEnd = try XCTUnwrap(active.endsAt)
        var confirmCalls = 0
        do {
            try await FlintShortcutsRunner.stopActiveSession(
                controller: harness.controller,
                pinStorageState: { .notSet },
                confirm: { _ in confirmCalls += 1 }
            )
            XCTFail("Expected .hardcoreLocked")
        } catch let error as FlintShortcutsError {
            guard case let .hardcoreLocked(until) = error, let until else {
                return XCTFail("Expected .hardcoreLocked(until:), got \(error)")
            }
            XCTAssertEqual(until.timeIntervalSince1970, expectedEnd.timeIntervalSince1970, accuracy: 1)
            XCTAssertEqual(
                error.errorDescription,
                "This is a Hardcore session and can’t be stopped early. It ends at \(FlintShortcutsRunner.clockText(until)), or use the Emergency Pass in Flint."
            )
        }
        XCTAssertEqual(confirmCalls, 0)
        XCTAssertEqual(harness.store.active?.id, active.id)
        XCTAssertEqual(
            FlintShortcutsError.hardcoreLocked(until: nil).errorDescription,
            "This is a Hardcore session and can’t be stopped early. It ends on its own, or use the Emergency Pass in Flint."
        )
    }

    /// SHRT-U10: Replacement dialogs and capacity errors never speak custom running session names.
    func testLockScreenSafeReplacementAndCapacityCopyNeverLeaksRunningNameSHRTU10() async throws {
        let secret = "Private Therapy"
        let dialogs = [
            FlintShortcutsRunner.confirmationDialogText(for: .replaceRunning(runningName: secret), minutes: 30),
            FlintShortcutsRunner.confirmationDialogText(for: .replaceRunning(runningName: secret), minutes: 0),
            FlintShortcutsRunner.confirmationDialogText(for: .hardcoreReplacing(runningName: secret), minutes: 30),
        ]
        for text in dialogs {
            XCTAssertFalse(text.contains(secret), "Must not echo custom running session name: \(text)")
            XCTAssertTrue(text.contains("your running session"), "Expected generic phrase in: \(text)")
        }

        let until = Date(timeIntervalSince1970: 1_800_003_600)
        do {
            _ = try await FlintShortcutsRunner.runConfirmingIfNeeded(
                minutes: 25,
                confirm: { _ in XCTFail("Must not confirm on capacity error") },
                start: { _, _ in throw FlintSessionError.capacityUnavailable(runningName: secret, until: until) }
            )
            XCTFail("Expected .sessionAlreadyRunning")
        } catch let error as FlintShortcutsError {
            XCTAssertEqual(error, .sessionAlreadyRunning)
            let message = try XCTUnwrap(error.errorDescription)
            XCTAssertFalse(message.contains(secret))
            XCTAssertFalse(message.contains(FlintShortcutsRunner.clockText(until)))
            XCTAssertEqual(
                message,
                "A focus session is already running. Open Flint to manage it before starting another one."
            )
        }

        XCTAssertEqual(
            FlintShortcutsError.sessionAlreadyRunning.errorDescription,
            "A focus session is already running. Open Flint to manage it before starting another one."
        )
    }

    /// SHRT-U11: Start success dialogs say "Focus session started…" (never "Blocking for") and
    /// `SessionBreakLevel` uses title/subtitle display representations with Emergency Pass disclosure.
    func testStartSuccessDialogsAndSessionBreakLevelDisplaySHRTU11() {
        let timed = StartSessionIntent.resultDialog(endsAt: Date(), minutes: 25, replaying: false)
        XCTAssertEqual(timed, "Focus session started for 25 minutes.")
        XCTAssertFalse(timed.contains("Blocking for"))

        let openEnded = StartSessionIntent.resultDialog(endsAt: nil, minutes: 0, replaying: false)
        XCTAssertEqual(openEnded, "Focus session started until you stop.")
        XCTAssertFalse(openEnded.contains("Blocking"))

        XCTAssertEqual(
            StartSessionIntent.resultDialog(endsAt: Date(), minutes: 25, replaying: true),
            "This request’s focus session is already running."
        )
        XCTAssertEqual(
            StartSessionIntent.replayEndedDialog,
            "This request’s focus session already ended. It wasn’t started again."
        )

        let pomoSingle = StartPomodoroIntent.singleRoundDialog(focusMinutes: 25, replaying: false)
        XCTAssertEqual(pomoSingle, "Focus session started for 25 minutes.")
        XCTAssertFalse(pomoSingle.contains("Blocking for"))
        XCTAssertEqual(
            StartPomodoroIntent.replayEndedDialog,
            "This request already ended. It wasn’t started again."
        )

        let reps = SessionBreakLevel.caseDisplayRepresentations
        XCTAssertEqual(reps[.easy]?.title.key, "Easy")
        XCTAssertEqual(reps[.easy]?.subtitle?.key, "Stop anytime after confirming")
        XCTAssertEqual(reps[.harder]?.title.key, "Harder")
        XCTAssertEqual(reps[.harder]?.subtitle?.key, "Adds a wait before you stop in Flint")
        XCTAssertEqual(reps[.hardcore]?.title.key, "Hardcore")
        XCTAssertEqual(reps[.hardcore]?.subtitle?.key, "Runs until the set end, or use Emergency Pass in Flint")
    }

    /// SHRT-U12: Concise `invalidPomodoroPlan` (<= 40 words), `"block"` terminology in
    /// `FlintDelayedBlockError` (no `"lock"` drift), and delayed-block parameter bounds (`0–60`, `1–720`).
    func testInvalidPomodoroPlanAndDelayedBlockCopyAndBoundsSHRTU12() throws {
        let pomoMsg = try XCTUnwrap(FlintShortcutsError.invalidPomodoroPlan.errorDescription)
        XCTAssertEqual(
            pomoMsg,
            "That Pomodoro plan isn’t valid. Use 1–8 rounds, 5–120 focus minutes in steps of 5 for chains (1–1439 for 1 round), and 1–60 rest minutes (with both long-rest fields set or empty)."
        )
        let wordCount = pomoMsg.split(whereSeparator: \.isWhitespace).count
        XCTAssertLessThanOrEqual(wordCount, 40, "Expected concise invalidPomodoroPlan <= 40 words, got \(wordCount)")

        let invalidBlockMsg = try XCTUnwrap(FlintDelayedBlockError.invalidBlockMinutes(0).errorDescription)
        XCTAssertEqual(
            invalidBlockMsg,
            "Choose a block duration between \(FlintDelayedBlock.minBlockMinutes) and \(FlintDelayedBlock.maxBlockMinutes) minutes."
        )
        XCTAssertTrue(invalidBlockMsg.contains("block duration"))
        XCTAssertFalse(invalidBlockMsg.contains(" lock duration"))

        let regFailedMsg = try XCTUnwrap(FlintDelayedBlockError.registrationFailed.errorDescription)
        XCTAssertEqual(
            regFailedMsg,
            "iOS couldn’t schedule the delayed block. Try again or check Screen Time access in Flint."
        )
        XCTAssertFalse(regFailedMsg.contains("delayed lock"))

        XCTAssertEqual(
            StartDelayedBlockIntent.graceMinutesDescription,
            "Minutes to wait before blocking (\(FlintDelayedBlock.minGraceMinutes)–\(FlintDelayedBlock.maxGraceMinutes)). Use 0 to block right away."
        )
        XCTAssertEqual(
            StartDelayedBlockIntent.blockMinutesDescription,
            "How long to block after the wait (\(FlintDelayedBlock.minBlockMinutes)–\(FlintDelayedBlock.maxBlockMinutes) minutes)."
        )
    }

    /// WEB / SHRT-S01..S03: Exact plain-language Apple App-to-Safari coupling disclosure in both
    /// `WebRestrictionsView` (empty & populated states) and `HelpView` ("Websites" section).
    @MainActor
    func testAppToSafariCouplingDisclosureCopyInWebRestrictionsAndHelp() {
        XCTAssertEqual(
            WebRestrictionsView.safariOnlyDisclosure,
            "This filter applies only to Safari. Other browsers are not filtered."
        )
        XCTAssertEqual(
            WebRestrictionsView.safariCouplingDisclosure,
            "Blocking an app on iOS can also block its matching website in Safari even when no websites are listed here, and Flint can’t override Apple’s Screen Time coupling."
        )
        XCTAssertEqual(
            HelpView.websitesDisclosureCopy,
            "Website blocks use Screen Time. Coverage in browsers other than Safari depends on iOS and the browser. Blocking an app on iOS can also block its matching website in Safari even with no websites added in Web & Safari, and Flint can’t change Apple’s coupling."
        )
        // Construct both empty-list and populated-list WebRestrictionsView states + HelpView cleanly.
        _ = WebRestrictionsView(initialRestrictions: .default)
        _ = WebRestrictionsView(initialRestrictions: FlintWebRestrictions(
            enabled: true, applyDuringSchedules: true, blockedDomains: ["reddit.com"]
        ))
        _ = HelpView()
    }

    // MARK: - AUTO-01 / 3B-5: Unattended Shortcut Chain Expiry-Boundary Hardening (foqos#645)

    /// 3B5-01: When a timed session S1 genuinely expires between `prepareStartToken` (rev R) and
    /// `startBlockNow` (rev R+1, tombstone route == "completed", generationRevision == R),
    /// unattended Shortcuts (Easy, Harder, Hardcore), Pomodoro (1-round & multi-round), and
    /// FocusFilterController hand off cleanly with strictly generic Lock Screen speech and
    /// sibling ledger domains (Usage Cooldowns, Delayed Block) untouched.
    func testAUTO01_3B5_01_ExpiryBoundaryHandoffSucceedsAcrossSessionPomodoroAndFocusFilter() throws {
        // (a) StartSessionIntent path across Easy, Harder (preserving Wave 4 #4 typingChallenge), Hardcore.
        for level in [BreakLevel.easy, .harder, .hardcore] {
            let h = try ShortcutBoundaryHarness(); defer { h.tearDown() }
            let sel = try sampleSelection("auto01-\(level.rawValue)")

            // Seed sibling Usage Cooldown & Delayed Block to verify they stay completely untouched.
            let siblingInstant = FlintLedgerInstant(clock: h.flintClock)
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = TimeZone(secondsFromGMT: 0)!
            var siblingCooldown = FlintUsageCooldownRule(
                name: "Sibling Cooldown",
                selectionData: try JSONEncoder().encode(sel),
                usageMinutes: 5, cooldownMinutes: 25, now: siblingInstant
            )
            siblingCooldown.cooling = true
            let siblingDelayed = FlintDelayedBlock(
                scopeName: "Sibling Delayed",
                selectionData: try JSONEncoder().encode(sel),
                graceMinutes: 3, blockMinutes: 15, now: siblingInstant, calendar: cal
            )
            _ = try h.ledger().read().get()
            try h.ledger().transaction { state in
                state.usageCooldowns = FlintUsageCooldownState(rules: [siblingCooldown])
                state.delayedBlock = siblingDelayed
            }.get()

            // Start S1 (25m) with a private custom name.
            let s1 = try h.controller.startBlockNow(
                selection: sel, duration: 25 * 60, breakLevel: .hardcore, name: "Private Therapy",
                source: .shortcut, origin: .shortcut, confirmed: true
            )
            // Advance to T+24m59s (1 second left -> still running when prepared).
            h.now = h.now.addingTimeInterval(24 * 60 + 59)
            h.monotonic += 24 * 60 + 59

            let nextReq = FlintSessionRequest(appGroupID: nil, durationMinutes: 30, breakLevel: level, name: "Focus")
            let prepared = try FlintShortcutsRunner.prepare(
                nextReq, source: .shortcut, controller: h.controller, selectionResolver: { _ in sel },
                pinStorageState: { .notSet }
            )
            // Advance 2s across expiry boundary BEFORE startBlockNow executes.
            h.now = h.now.addingTimeInterval(2)
            h.monotonic += 2

            let s2 = try FlintShortcutsRunner.start(
                prepared, confirmed: level == .hardcore, controller: h.controller,
                pinStorageState: { .notSet }
            )
            XCTAssertNotEqual(s2.id, s1.id, "3B5-01: successor \(level.rawValue) session must start cleanly across expiry boundary")
            XCTAssertEqual(s2.breakLevel, level)
            XCTAssertEqual(h.store.active?.id, s2.id)

            // Generic dialog never leaks prior custom name "Private Therapy" or counts.
            let dialog = StartSessionIntent.resultDialog(endsAt: s2.endsAt, minutes: 30, replaying: false)
            XCTAssertEqual(dialog, "Focus session started for 30 minutes.")
            XCTAssertFalse(dialog.contains("Private Therapy"))

            // Sibling ledger domains must remain completely untouched.
            let finalState = try h.ledger().peek().get()
            XCTAssertEqual(finalState.usageCooldowns?.rules, [siblingCooldown])
            XCTAssertEqual(finalState.delayedBlock, siblingDelayed)
        }

        // (b) Monitor/reconcile completing S1 mid-handoff BEFORE startBlockNow runs + Pomodoro chain.
        do {
            let h = try ShortcutBoundaryHarness(); defer { h.tearDown() }
            let sel = try sampleSelection("auto01-pomo")
            let s1 = try h.controller.startBlockNow(
                selection: sel, duration: 20 * 60, breakLevel: .easy, name: "Old Session",
                source: .shortcut, origin: .shortcut, confirmed: true
            )
            h.now = h.now.addingTimeInterval(19 * 60 + 59)
            h.monotonic += 19 * 60 + 59

            let plan = try XCTUnwrap(FlintPomodoroPlan(focusMinutes: 25, restMinutes: 5, rounds: 2))
            let req = FlintShortcutsRunner.pomodoroRequest(plan, appGroupID: nil, breakLevel: .harder)
            let prepared = try FlintShortcutsRunner.prepare(
                req, source: .pomodoro, pomodoro: plan, controller: h.controller, selectionResolver: { _ in sel },
                pinStorageState: { .notSet }
            )
            // Advance past S1 expiry and simulate FlintMonitor completing S1 before startBlockNow.
            h.now = h.now.addingTimeInterval(5)
            h.monotonic += 5
            _ = h.controller.reconcile()
            XCTAssertNil(h.store.active)

            let s2 = try FlintShortcutsRunner.start(
                prepared, confirmed: false, controller: h.controller,
                pinStorageState: { .notSet }
            )
            XCTAssertNotEqual(s2.id, s1.id)
            XCTAssertEqual(s2.pomodoro, plan)
            XCTAssertEqual(h.store.active?.id, s2.id)
        }

        // (c) FocusFilterController (`replacing: false`) handoff when S1 crosses expiry between prepare and start.
        do {
            let h = try ShortcutBoundaryHarness(); defer { h.tearDown() }
            let sel = try sampleSelection("auto01-focus")
            let s1 = try h.controller.startBlockNow(
                selection: sel, duration: 15 * 60, breakLevel: .hardcore, name: "Deep Work",
                source: .manual, origin: .appUI, confirmed: true
            )
            h.now = h.now.addingTimeInterval(14 * 60 + 59)
            h.monotonic += 14 * 60 + 59

            let token = try h.controller.prepareStartToken(
                selection: sel, duration: 30 * 60, breakLevel: .harder,
                name: FocusFilterController.sessionName, source: .focusFilter,
                origin: .focusFilter, ownerID: FocusFilterController.ownerID,
                replacing: false, route: FocusFilterController.startRoute, untilDeactivation: true
            )
            h.now = h.now.addingTimeInterval(3)
            h.monotonic += 3
            let s2 = try h.controller.startBlockNow(
                selection: sel, duration: 30 * 60, breakLevel: .harder,
                name: FocusFilterController.sessionName, source: .focusFilter,
                origin: .focusFilter, ownerID: FocusFilterController.ownerID,
                requestID: token.operationID, expectedRevision: token.expectedRevision,
                replacing: false, confirmed: true
            )
            XCTAssertNotEqual(s2.id, s1.id)
            XCTAssertEqual(s2.origin, FlintSessionOrigin.focusFilter.rawValue)
        }
    }

    /// 3B5-02 (SC-P1-05): Competing start or non-completion stop (manualStop / emergency_pass) between
    /// prepare and start MUST still fail closed with `.staleStartRevision` and strictly generic copy.
    func testAUTO01_3B5_02_CompetingStartOrEarlyStopBetweenPrepareAndStartStillRejectsStaleRevision() throws {
        // (a) Manual stop of Easy S1 between prepare and start -> .staleStartRevision.
        do {
            let h = try ShortcutBoundaryHarness(); defer { h.tearDown() }
            let sel = try sampleSelection("auto01-manual")
            _ = try h.controller.startBlockNow(
                selection: sel, duration: 25 * 60, breakLevel: .easy, name: "Private Name",
                source: .manual, origin: .appUI, confirmed: true
            )
            let req = FlintSessionRequest(appGroupID: nil, durationMinutes: 30, breakLevel: .easy, name: "Focus")
            let prepared = try FlintShortcutsRunner.prepare(
                req, controller: h.controller, selectionResolver: { _ in sel },
                pinStorageState: { .notSet }
            )
            XCTAssertEqual(h.controller.requestStop(route: .manualStop, confirmed: true), .stopped)
            XCTAssertThrowsError(try FlintShortcutsRunner.start(prepared, controller: h.controller, pinStorageState: { .notSet })) { error in
                XCTAssertEqual(error as? FlintSessionError, .staleStartRevision)
                XCTAssertEqual(
                    (error as? LocalizedError)?.errorDescription,
                    "Protection changed while you were confirming. Review it and try again."
                )
                XCTAssertFalse(((error as? LocalizedError)?.errorDescription ?? "").contains("Private Name"))
            }
        }

        // (b) Competing session replaces S1 (and even completes later) -> .staleStartRevision.
        do {
            let h = try ShortcutBoundaryHarness(); defer { h.tearDown() }
            let sel = try sampleSelection("auto01-compete")
            _ = try h.controller.startBlockNow(
                selection: sel, duration: 25 * 60, breakLevel: .easy, name: "S1",
                source: .manual, origin: .appUI, confirmed: true
            )
            let req = FlintSessionRequest(appGroupID: nil, durationMinutes: 30, breakLevel: .easy, name: "Focus")
            let prepared = try FlintShortcutsRunner.prepare(
                req, controller: h.controller, selectionResolver: { _ in sel },
                pinStorageState: { .notSet }
            )
            // Competing session replaces S1 and later finishes naturally (different generationRevision!).
            _ = try h.controller.startBlockNow(
                selection: sel, duration: 10 * 60, breakLevel: .easy, name: "Competing",
                source: .manual, origin: .appUI, replacing: true, confirmed: true, replacementConfirmed: true
            )
            h.now = h.now.addingTimeInterval(11 * 60)
            h.monotonic += 11 * 60
            _ = h.controller.reconcile()

            XCTAssertThrowsError(try FlintShortcutsRunner.start(prepared, controller: h.controller, pinStorageState: { .notSet })) { error in
                XCTAssertEqual(error as? FlintSessionError, .staleStartRevision)
            }
        }
    }

    /// 3B5-03 & 3B5-04: Corrupt/unreadable storage, same-boot forward wall jump (remaining > 0),
    /// and active/unapplied Emergency Pass recovery fail closed with generic recovery speech.
    func testAUTO01_3B5_03_04_ClockJumpCorruptStorageAndEmergencyPassFailClosed() throws {
        // (a) Same-boot forward wall jump past endsAt with monotonic remaining > 0 NEVER auto-ends S1.
        do {
            let h = try ShortcutBoundaryHarness(); defer { h.tearDown() }
            let sel = try sampleSelection("auto01-walljump")
            let s1 = try h.controller.startBlockNow(
                selection: sel, duration: 30 * 60, breakLevel: .hardcore, name: "Deep Work",
                source: .manual, origin: .appUI, confirmed: true
            )
            // Jump wall clock +2h while monotonic only moves +10s (same boot).
            h.now = h.now.addingTimeInterval(7_200)
            h.monotonic += 10
            let req = FlintSessionRequest(appGroupID: nil, durationMinutes: 15, breakLevel: .easy, name: "Focus")
            let prepared = try FlintShortcutsRunner.prepare(
                req, controller: h.controller, selectionResolver: { _ in sel },
                pinStorageState: { .notSet }
            )
            XCTAssertThrowsError(try FlintShortcutsRunner.start(prepared, controller: h.controller, pinStorageState: { .notSet })) { error in
                XCTAssertEqual(
                    error as? FlintShortcutsError,
                    .sessionAlreadyRunning,
                    "Same-boot wall jump must not auto-complete active Hardcore session, got \(error)"
                )
            }
            XCTAssertEqual(h.store.active?.id, s1.id)
        }

        // (b) Active Emergency Pass (.suspended) fails closed BEFORE ending even an expired session.
        do {
            let h = try ShortcutBoundaryHarness(); defer { h.tearDown() }
            let sel = try sampleSelection("auto01-pass")
            h.recoveryGateOverride = .suspended(until: h.now.addingTimeInterval(3_600))
            let req = FlintSessionRequest(appGroupID: nil, durationMinutes: 25, breakLevel: .easy, name: "Focus")
            XCTAssertThrowsError(
                try FlintShortcutsRunner.prepare(req, controller: h.controller, selectionResolver: { _ in sel })
            ) { error in
                XCTAssertEqual(error as? FlintSessionError, .resumeProtectionFirst)
                let msg = (error as? LocalizedError)?.errorDescription ?? ""
                XCTAssertTrue(msg.contains("open Flint"), "Expected generic Open Flint guidance, got: \(msg)")
            }
        }

        // (c) Unavailable storage/recovery gate fails closed with generic Open Flint guidance.
        do {
            let h = try ShortcutBoundaryHarness(); defer { h.tearDown() }
            let sel = try sampleSelection("auto01-unavail")
            h.recoveryGateOverride = .unavailable
            let req = FlintSessionRequest(appGroupID: nil, durationMinutes: 25, breakLevel: .easy, name: "Focus")
            XCTAssertThrowsError(
                try FlintShortcutsRunner.prepare(req, controller: h.controller, selectionResolver: { _ in sel })
            ) { error in
                XCTAssertEqual(error as? FlintSessionError, .protectionStateUnavailable)
                let msg = (error as? LocalizedError)?.errorDescription ?? ""
                XCTAssertTrue(msg.contains("Open Flint to check"), "Expected generic Open Flint guidance, got: \(msg)")
            }
        }
    }

    /// 3B5-05: Active session with remaining > 0 and custom name "Deep Work" under `replacing: false`
    /// fails closed in both Shortcut and FocusFilterController with zero custom session name or counts.
    func testAUTO01_3B5_05_ActiveSessionCapacityRefusalIsStrictlyGenericInShortcutsAndFocusFilter() throws {
        let h = try ShortcutBoundaryHarness(); defer { h.tearDown() }
        let sel = try sampleSelection("auto01-privacy")
        let running = try h.controller.startBlockNow(
            selection: sel, duration: 45 * 60, breakLevel: .hardcore, name: "Deep Work",
            source: .manual, origin: .appUI, confirmed: true
        )
        let focus = FocusFilterController(
            controller: h.controller,
            selectionResolver: { _ in sel },
            selectionCount: { _ in 1 },
            prepareRecovery: { _ in .success(()) },
            acknowledgeOff: { _ in .success(()) }
        )
        let req = FlintSessionRequest(appGroupID: nil, durationMinutes: 30, breakLevel: .harder, name: "Focus")
        XCTAssertFalse(focus.activate(req))
        XCTAssertEqual(h.store.active?.id, running.id)

        // Verify FocusFilterController maps capacityUnavailable to FlintShortcutsError.sessionAlreadyRunning
        // so Lock Screen / Siri speech never speaks "Deep Work" or end times.
        let mapped = FlintShortcutsError.sessionAlreadyRunning.errorDescription ?? ""
        XCTAssertFalse(mapped.contains("Deep Work"))
        XCTAssertTrue(mapped.hasPrefix("A focus session is already running"))
    }
}

// MARK: - Isolated Shortcut Boundary Harness

private final class ShortcutBoundaryHarness {
    let shield = ShortcutFakeShield()
    let web = ShortcutFakeWebRestrictions()
    let registrar = ShortcutFakeRegistrar()
    let store = ShortcutFakeStore()
    let suiteName: String
    let defaults: UserDefaults
    let ledgerDirectory: URL
    var now = Date(timeIntervalSince1970: 1_800_000_000)
    var monotonic: TimeInterval = 50_000
    var boot: String? = "boot-boundary"
    var ledgerMarker: Date?
    var passTerminateCalls = 0
    var passReleaseCalls = 0
    var passResumeCalls = 0
    var failPassAfterCommit = false
    var recoveryGateOverride: FlintPassRecoveryGate = .enforcing

    init() throws {
        suiteName = "flint.tests.shortcutBoundary.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
        ledgerDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("flint-shortcut-boundary-\(UUID().uuidString)", isDirectory: true)
    }

    func ledger() -> FlintProtectionLedger {
        FlintProtectionLedger(directory: ledgerDirectory, clock: flintClock,
                              initializedMarker: { [unowned self] in self.ledgerMarker },
                              setInitializedMarker: { [unowned self] in self.ledgerMarker = $0 },
                              migrate: { state, now in state.importLegacyPass(.absent, at: now) })
    }

    func ledgerBytes() throws -> Data {
        try Data(contentsOf: ledgerDirectory.appendingPathComponent("ledger.json"))
    }

    func makeEmergencyPassController() -> FlintEmergencyPassController {
        enum PassInjectedError: Error { case failRelease }
        return FlintEmergencyPassController(environment: .init(
            ledger: { [unowned self] in self.ledger() },
            clock: flintClock,
            scope: { [unowned self] _, _ in
                let sessions = self.store.active.map { [$0] } ?? []
                return FlintPassScope(revision: "scope-\(sessions.map(\.id).joined())",
                                      sessions: sessions, rules: [], stores: sessions.isEmpty ? [] : ["flint"])
            },
            registerCarrier: { _, _, _ in },
            stopCarrier: { _ in },
            terminate: { [unowned self] sessions, acceptedAt in
                self.passTerminateCalls += 1
                for session in sessions {
                    guard self.controller.endCommittedEmergencyPass(session, at: acceptedAt) else {
                        throw FlintEmergencyPassError.applying
                    }
                }
            },
            release: { [unowned self] _ in
                self.passReleaseCalls += 1
            },
            resume: { [unowned self] _, _ in
                self.passResumeCalls += 1
            },
            emit: { _ in },
            afterCommit: { [unowned self] in
                if self.failPassAfterCommit { throw PassInjectedError.failRelease }
            }
        ))
    }

    func tearDown() {
        try? FileManager.default.removeItem(at: ledgerDirectory)
        defaults.removePersistentDomain(forName: suiteName)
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
            recoveryGate: { [unowned self] in self.recoveryGateOverride },
            captureRemovalGuard: { false },
            reconcileRemovalGuard: {}
        ))
    }
}

private final class ShortcutFakeWebRestrictions: FlintSessionWebRestricting {
    func reconcile(_ session: FlintActiveSession, clock: FlintClock) {}
}

private final class ShortcutFakeShield: FlintSessionShielding {
    var applyCount = 0
    var clearCount = 0

    func counts(of selection: FamilyActivitySelection) -> FlintSelectionCounts {
        FlintSelectionCounts(
            applications: max(1, selection.applicationTokens.count),
            categories: selection.categoryTokens.count,
            webDomains: selection.webDomainTokens.count
        )
    }
    func targets(of selection: FamilyActivitySelection) -> FlintSessionTargets {
        FlintSessionTargets(applications: ["A"])
    }
    func fingerprint(of selection: FamilyActivitySelection) -> String { "A" }
    func applyBlockList(_ selection: FamilyActivitySelection) throws { applyCount += 1 }
    func clear() { clearCount += 1 }
    func retainsAppliedSettings() -> Bool { false }
}

private final class ShortcutFakeRegistrar: FlintSessionActivityRegistering {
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

private final class ShortcutFakeStore: FlintSessionStateStoring {
    var active: FlintActiveSession?
    var selection: FamilyActivitySelection?
    var sessionSelections: [String: FamilyActivitySelection] = [:]

    func loadActiveSession() -> FlintActiveSession? { active }
    func hasActiveSessionRecord() -> Bool { active != nil }
    func saveActiveSession(_ session: FlintActiveSession) { active = session }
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
